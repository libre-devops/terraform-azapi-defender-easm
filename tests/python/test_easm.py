"""Unit tests for scripts/easm.py. No network and no Azure: the data plane is an in-memory fake.

Run with `just test-python`."""

import json

import pytest
from azure.core.exceptions import HttpResponseError, ResourceNotFoundError

GROUP = {
    "description": "Contoso estate",
    "seeds": [{"kind": "domain", "name": "contoso.com"}, {"kind": "host", "name": "www.contoso.com"}],
    "excludes": [{"kind": "host", "name": "test.contoso.com"}],
    "names": ["Contoso"],
    "frequencyMilliseconds": 604800000,
}


class FakeResponse:
    def __init__(self, status):
        self.status_code = status
        self.reason = "fake"
        self.headers = {}

    def text(self):
        return ""


def http_error(status):
    if status == 404:
        return ResourceNotFoundError(message="not found", response=FakeResponse(404))
    return HttpResponseError(message=f"status {status}", response=FakeResponse(status))


class FakeGroups:
    """client.discovery_groups, with the same method names and argument order as the SDK."""

    def __init__(self, existing=None, failures=None, verdict=None):
        self.store = dict(existing or {})
        self.failures = {k: list(v) for k, v in (failures or {}).items()}
        self.verdict = verdict or {}
        self.calls = []

    def _maybe_fail(self, method):
        queue = self.failures.get(method)
        if queue:
            raise http_error(queue.pop(0))

    def get(self, name):
        self.calls.append(("get", name))
        self._maybe_fail("get")
        if name not in self.store:
            raise http_error(404)
        return self.store[name]

    def validate(self, name, body):
        self.calls.append(("validate", name))
        self._maybe_fail("validate")
        return self.verdict

    def put(self, name, body):
        self.calls.append(("put", name))
        self._maybe_fail("put")
        self.store[name] = dict(body, name=name, id=name, displayName=name)
        return self.store[name]

    def run(self, name):
        self.calls.append(("run", name))
        self._maybe_fail("run")

    def methods(self):
        return [method for method, _ in self.calls]


class Clock:
    """A clock that only moves when the code under test sleeps."""

    def __init__(self):
        self.now = 0.0
        self.sleeps = []

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


def reconcile(easm, groups, group=GROUP, run=True, timeout=600.0, clock=None):
    clock = clock or Clock()
    return easm.reconcile(groups, "contoso", group, run=run, deadline=clock() + timeout, sleep=clock.sleep, clock=clock)


# --- idempotency -----------------------------------------------------------------------------


def test_creates_a_missing_group_validates_first_and_runs_it(easm):
    groups = FakeGroups()
    result = reconcile(easm, groups)
    assert result.action == "created"
    assert result.run == "started"
    assert groups.methods() == ["get", "validate", "put", "run"]
    assert groups.store["contoso"]["seeds"] == GROUP["seeds"]


def test_leaves_an_identical_group_alone(easm):
    groups = FakeGroups(existing={"contoso": dict(easm.desired_body(GROUP), createdDate="2026-01-01")})
    result = reconcile(easm, groups)
    assert result.action == "unchanged"
    assert groups.methods() == ["get"]


def test_running_twice_writes_once(easm):
    groups = FakeGroups()
    assert reconcile(easm, groups).action == "created"
    assert reconcile(easm, groups).action == "unchanged"
    assert groups.methods().count("put") == 1
    assert groups.methods().count("run") == 1


def test_order_and_case_of_dns_seeds_do_not_count_as_a_change(easm):
    reordered = dict(
        easm.desired_body(GROUP),
        seeds=[{"kind": "host", "name": "WWW.Contoso.com"}, {"kind": "domain", "name": "CONTOSO.COM"}],
    )
    groups = FakeGroups(existing={"contoso": reordered})
    assert reconcile(easm, groups).action == "unchanged"


def test_attribute_seeds_are_compared_exactly(easm):
    desired = dict(GROUP, seeds=[{"kind": "attribute", "name": "Contoso Ltd"}])
    groups = FakeGroups(existing={"contoso": dict(easm.desired_body(desired), seeds=[{"kind": "attribute", "name": "contoso ltd"}])})
    result = reconcile(easm, groups, group=desired)
    assert result.action == "updated"
    assert result.changed == ["seeds"]


def test_updates_a_group_whose_seeds_differ_and_reports_what_changed(easm):
    stale = dict(easm.desired_body(GROUP), seeds=[{"kind": "domain", "name": "contoso.com"}])
    groups = FakeGroups(existing={"contoso": stale})
    result = reconcile(easm, groups)
    assert result.action == "updated"
    assert result.changed == ["seeds"]
    assert groups.methods() == ["get", "validate", "put", "run"]
    assert groups.store["contoso"]["seeds"] == GROUP["seeds"]


def test_reports_every_changed_field(easm):
    stale = dict(easm.desired_body(GROUP), description="old", names=[], frequencyMilliseconds=0, excludes=[])
    result = reconcile(easm, FakeGroups(existing={"contoso": stale}))
    assert result.changed == ["description", "excludes", "names", "frequencyMilliseconds"]


def test_tier_and_template_are_compared_only_when_set(easm):
    served = dict(easm.desired_body(GROUP), tier="advanced", templateId="t-1")
    assert reconcile(easm, FakeGroups(existing={"contoso": served})).action == "unchanged"
    pinned = dict(GROUP, tier="basic")
    result = reconcile(easm, FakeGroups(existing={"contoso": served}), group=pinned)
    assert result.changed == ["tier"]


def test_run_false_writes_without_starting_a_run(easm):
    groups = FakeGroups()
    result = reconcile(easm, groups, run=False)
    assert result.run == "not requested"
    assert "run" not in groups.methods()


# --- failures and retries --------------------------------------------------------------------


def test_a_rejected_group_is_never_written(easm):
    groups = FakeGroups(
        verdict={"error": {"code": "InvalidSeed", "message": "bad seed", "details": [{"code": "Seed", "message": "ftp://x"}]}}
    )
    with pytest.raises(easm.ValidationFailed, match=r"InvalidSeed: bad seed .*Seed: ftp://x"):
        reconcile(easm, groups)
    assert "put" not in groups.methods()


def test_retries_403_while_a_role_assignment_settles(easm):
    clock = Clock()
    groups = FakeGroups(failures={"get": [403, 403]})
    assert reconcile(easm, groups, clock=clock).action == "created"
    assert clock.sleeps == [5.0, 10.0]


def test_retries_404_on_writes_while_a_new_workspace_settles(easm):
    groups = FakeGroups(failures={"put": [404]})
    assert reconcile(easm, groups).action == "created"
    assert groups.methods() == ["get", "validate", "put", "put", "run"]


def test_gives_up_at_the_deadline(easm):
    groups = FakeGroups(failures={"get": [403] * 50})
    clock = Clock()
    with pytest.raises(HttpResponseError):
        reconcile(easm, groups, timeout=60.0, clock=clock)
    assert sum(clock.sleeps) <= 60.0


def test_other_errors_fail_fast(easm):
    clock = Clock()
    with pytest.raises(HttpResponseError):
        reconcile(easm, FakeGroups(failures={"get": [400]}), clock=clock)
    assert clock.sleeps == []


# --- inputs ----------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("endpoint", "location", "host"),
    [
        (
            "https://westeurope.easm.defender.microsoft.com/subscriptions/s/resourceGroups/r/workspaces/w",
            "",
            "westeurope.easm.defender.microsoft.com",
        ),
        ("westeurope.easm.defender.microsoft.com", "", "westeurope.easm.defender.microsoft.com"),
        ("HTTPS://EastUS.easm.defender.microsoft.com", "", "eastus.easm.defender.microsoft.com"),
        ("", "West Europe", "westeurope.easm.defender.microsoft.com"),
    ],
)
def test_endpoint_host(easm, endpoint, location, host):
    assert easm.endpoint_host(endpoint, location) == host


def test_endpoint_host_needs_something(easm):
    with pytest.raises(easm.InputError):
        easm.endpoint_host("", "")


def full_env(**overrides):
    env = {
        "EASM_ENDPOINT": "https://westeurope.easm.defender.microsoft.com",
        "EASM_LOCATION": "westeurope",
        "EASM_SUBSCRIPTION_ID": "00000000-0000-0000-0000-000000000000",
        "EASM_RESOURCE_GROUP": "rg-ldo-euw-dev-001",
        "EASM_WORKSPACE": "easm-ldo-euw-dev-001",
        "EASM_API_VERSION": "2022-11-01-preview",
        "EASM_GROUP_NAME": "contoso",
        "EASM_GROUP": json.dumps(GROUP),
        "EASM_RUN": "true",
        "EASM_CLIENT_ID": "",
        "EASM_TENANT_ID": "11111111-1111-1111-1111-111111111111",
        "EASM_READY_TIMEOUT": "30",
    }
    env.update(overrides)
    return env


def test_load_settings_reads_the_module_contract(easm):
    settings = easm.load_settings(full_env())
    assert settings.host == "westeurope.easm.defender.microsoft.com"
    assert settings.group == GROUP
    assert settings.run is True
    assert settings.client_id is None
    assert settings.ready_timeout == 30.0


@pytest.mark.parametrize(
    "overrides",
    [
        {"EASM_GROUP": ""},
        {"EASM_GROUP": "not json"},
        {"EASM_GROUP": "[]"},
        {"EASM_WORKSPACE": " "},
        {"EASM_READY_TIMEOUT": "soon"},
        {"EASM_READY_TIMEOUT": "-1"},
    ],
)
def test_load_settings_rejects_bad_input(easm, overrides):
    with pytest.raises(easm.InputError):
        easm.load_settings(full_env(**overrides))


def test_main_returns_2_on_bad_input(easm, capsys):
    assert easm.main(full_env(EASM_GROUP_NAME=""), client_factory=lambda s: None) == 2
    assert "EASM_GROUP_NAME is not set" in capsys.readouterr().err


def test_main_prints_a_summary_and_returns_0(easm, capsys):
    groups = FakeGroups()

    class Client:
        discovery_groups = groups

    assert easm.main(full_env(), client_factory=lambda s: Client()) == 0
    out = json.loads(capsys.readouterr().out)
    assert out == {"group": "contoso", "action": "created", "changed": [], "run": "started"}


def test_main_explains_a_403(easm, capsys):
    class Client:
        discovery_groups = FakeGroups(failures={"get": [403] * 50})

    assert easm.main(full_env(EASM_READY_TIMEOUT="0"), client_factory=lambda s: Client()) == 1
    assert "Contributor" in capsys.readouterr().err


# --- sign-in ---------------------------------------------------------------------------------

ALLOWED_CREDENTIALS = {"WorkloadIdentityCredential", "ManagedIdentityCredential"}


def chain(credential):
    return [type(c).__name__ for c in credential.credentials]


def test_credential_chain_is_managed_identity_only(easm, monkeypatch):
    # Make every credential DefaultAzureCredential knows about look available, then check that only
    # the managed identity ones made it into the chain.
    monkeypatch.setenv("AZURE_CLIENT_SECRET", "not-a-real-secret")
    monkeypatch.setenv("AZURE_USERNAME", "someone@example.com")
    monkeypatch.setenv("AZURE_PASSWORD", "not-a-real-password")
    monkeypatch.setenv("AZURE_FEDERATED_TOKEN_FILE", "/dev/null")
    monkeypatch.setenv("AZURE_CLIENT_ID", "22222222-2222-2222-2222-222222222222")
    monkeypatch.setenv("AZURE_TENANT_ID", "11111111-1111-1111-1111-111111111111")
    names = chain(easm.credential(None, "11111111-1111-1111-1111-111111111111"))
    assert set(names) == ALLOWED_CREDENTIALS
    assert names[0] == "WorkloadIdentityCredential"


def test_credential_chain_without_workload_identity_is_the_managed_identity_endpoint(easm, monkeypatch):
    for var in ("AZURE_FEDERATED_TOKEN_FILE", "AZURE_CLIENT_ID", "AZURE_TENANT_ID", "AZURE_TOKEN_CREDENTIALS"):
        monkeypatch.delenv(var, raising=False)
    assert chain(easm.credential("33333333-3333-3333-3333-333333333333", None)) == ["ManagedIdentityCredential"]


def test_main_ignores_azure_token_credentials(easm, monkeypatch, capsys):
    monkeypatch.setenv("AZURE_TOKEN_CREDENTIALS", "AzureCliCredential")

    class Client:
        discovery_groups = FakeGroups()

    assert easm.main(full_env(), client_factory=lambda s: Client()) == 0
    assert "ignoring AZURE_TOKEN_CREDENTIALS" in capsys.readouterr().err
    import os

    assert "AZURE_TOKEN_CREDENTIALS" not in os.environ


def test_build_client_points_the_sdk_at_the_workspace(easm, monkeypatch):
    for var in ("AZURE_FEDERATED_TOKEN_FILE", "AZURE_TOKEN_CREDENTIALS"):
        monkeypatch.delenv(var, raising=False)
    client = easm.build_client(easm.load_settings(full_env()))
    config = client._config
    assert config.endpoint == "westeurope.easm.defender.microsoft.com"
    assert config.workspace_name == "easm-ldo-euw-dev-001"
    assert config.resource_group_name == "rg-ldo-euw-dev-001"
    assert config.api_version == "2022-11-01-preview"
    assert config.credential_scopes == ["https://easm.defender.microsoft.com/.default"]
