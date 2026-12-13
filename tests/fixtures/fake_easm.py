"""Checks the environment Terraform hands the discovery group script, then runs the real
scripts/easm.py main() against an in-memory data plane.

Called by fake-python from tests/discovery_group_script.tftest.hcl. Standard library only, so it
runs on any python3. The expected values mirror the variables and mocks in that test file.
"""

import importlib.util
import json
import os
import sys

EXPECTED = {
    "EASM_ENDPOINT": (
        "https://westeurope.easm.defender.microsoft.com/subscriptions/00000000-0000-0000-0000-000000000000"
        "/resourceGroups/rg-ldo-euw-tst-001/workspaces/easm-ldo-euw-tst-001"
    ),
    "EASM_LOCATION": "westeurope",
    "EASM_SUBSCRIPTION_ID": "00000000-0000-0000-0000-000000000000",
    "EASM_RESOURCE_GROUP": "rg-ldo-euw-tst-001",
    "EASM_WORKSPACE": "easm-ldo-euw-tst-001",
    "EASM_API_VERSION": "2022-11-01-preview",
    "EASM_CLIENT_ID": "22222222-2222-2222-2222-222222222222",
    "EASM_TENANT_ID": "11111111-1111-1111-1111-111111111111",
    "EASM_READY_TIMEOUT": "5",
    "EASM_RUNNER": "python",
}

BODY_KEYS = {"description", "seeds", "excludes", "names", "frequencyMilliseconds"}


def fail(message):
    print(f"fake-python: {message}", file=sys.stderr)
    sys.exit(1)


for name, expected in EXPECTED.items():
    if os.environ.get(name) != expected:
        fail(f"{name} is {os.environ.get(name)!r}, expected {expected!r}")

group_name = os.environ.get("EASM_GROUP_NAME")
if group_name not in ("contoso", "fabrikam"):
    fail(f"EASM_GROUP_NAME is {group_name!r}")

group = json.loads(os.environ["EASM_GROUP"])
if set(group) != BODY_KEYS:
    fail(f"EASM_GROUP has keys {sorted(group)}, expected {sorted(BODY_KEYS)}")
if group["frequencyMilliseconds"] != 604800000:
    fail(f"frequencyMilliseconds is {group['frequencyMilliseconds']}")

expect_run = group_name == "contoso"
if os.environ.get("EASM_RUN") != ("true" if expect_run else "false"):
    fail(f"EASM_RUN is {os.environ.get('EASM_RUN')!r} for {group_name}")

spec = importlib.util.spec_from_file_location("easm", sys.argv[1])
easm = importlib.util.module_from_spec(spec)
sys.modules["easm"] = easm  # dataclasses look their module up while the class is built
spec.loader.exec_module(easm)


class NotFound(Exception):
    status_code = 404


class Groups:
    def __init__(self):
        self.store = {}
        self.calls = []

    def get(self, name):
        self.calls.append("get")
        if name not in self.store:
            raise NotFound(name)
        return self.store[name]

    def validate(self, name, body):
        self.calls.append("validate")
        return {}

    def put(self, name, body):
        self.calls.append("put")
        self.store[name] = body
        return body

    def run(self, name):
        self.calls.append("run")


groups = Groups()


class Client:
    discovery_groups = groups


def client_factory(settings):
    if settings.host != "westeurope.easm.defender.microsoft.com":
        fail(f"the SDK would be given host {settings.host!r}")
    if settings.client_id != EXPECTED["EASM_CLIENT_ID"] or settings.tenant_id != EXPECTED["EASM_TENANT_ID"]:
        fail("the managed identity client id or tenant did not reach the credential")
    return Client()


code = easm.main(os.environ, client_factory=client_factory)
if code != 0:
    sys.exit(code)

expected_calls = ["get", "validate", "put", "run"] if expect_run else ["get", "validate", "put"]
if groups.calls != expected_calls:
    fail(f"data plane calls were {groups.calls}, expected {expected_calls}")
if groups.store[group_name] != easm.desired_body(group):
    fail("the group written is not the group Terraform asked for")
