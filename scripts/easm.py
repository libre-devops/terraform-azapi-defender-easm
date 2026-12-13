#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = [
#     "azure-defender-easm==1.0.0b1",
#     "azure-identity==1.27.1",
# ]
# ///
"""Create or update one Microsoft Defender EASM discovery group, idempotently.

Discovery groups live on the EASM data plane (https://<region>.easm.defender.microsoft.com), not in
ARM, so azapi cannot manage them. The module's terraform_data runs this script through
scripts/run.sh when a group's settings change. It reads the group first and writes only when the
group is missing or differs from what was asked for, so running it again changes nothing.

Inputs come from environment variables, set by the terraform_data in main.tf:

    EASM_ENDPOINT          the workspace's properties.dataPlaneEndpoint (a URL or a bare host)
    EASM_LOCATION          the workspace region, used for the host when EASM_ENDPOINT is empty
    EASM_SUBSCRIPTION_ID   the subscription the workspace is in
    EASM_RESOURCE_GROUP    the resource group the workspace is in
    EASM_WORKSPACE         the workspace name
    EASM_API_VERSION       the data plane api-version
    EASM_GROUP_NAME        the discovery group name
    EASM_GROUP             the group as JSON, in the data plane's own field names
    EASM_RUN               "true" to start a discovery run after creating or changing the group
    EASM_CLIENT_ID         optional client id of a user-assigned managed identity
    EASM_TENANT_ID         the tenant, for workload identity federation
    EASM_READY_TIMEOUT     seconds to keep retrying while a new workspace or role assignment settles

Sign-in is managed identity only: workload identity federation (AZURE_FEDERATED_TOKEN_FILE) or the
managed identity endpoint. Every credential in DefaultAzureCredential that signs in a user, reads a
developer tool's login or takes a secret from the environment is switched off, so the script can
never fall back to whoever last ran az login.
"""

from __future__ import annotations

import json
import os
import sys
import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlparse

LOG_PREFIX = "defender-easm"

# Seed kinds the data plane matches without regard to case: DNS names, email addresses, AS numbers
# and CIDR blocks. Attribute seeds are free text, so they are compared exactly.
CASE_INSENSITIVE_KINDS = frozenset({"as", "contact", "domain", "host", "ipblock"})

# A role assignment made in the same apply can take minutes to reach the data plane, so 401 and 403
# are retried until the deadline. Writes also retry 404 and 409: a workspace ARM reports as created
# can still be provisioning its data plane for a short while.
READ_RETRY_STATUSES = frozenset({401, 403})
WRITE_RETRY_STATUSES = frozenset({401, 403, 404, 409})

DEFAULT_READY_TIMEOUT_SECONDS = 600.0


class InputError(Exception):
    """The environment the module passes in is incomplete or malformed."""


class ValidationFailed(Exception):
    """The data plane's validate call rejected the group."""


@dataclass(frozen=True)
class Settings:
    host: str
    subscription_id: str
    resource_group: str
    workspace: str
    api_version: str
    group_name: str
    group: dict[str, Any]
    run: bool
    client_id: str | None
    tenant_id: str | None
    ready_timeout: float


@dataclass(frozen=True)
class Result:
    action: str
    changed: list[str] = field(default_factory=list)
    run: str = "skipped"


def log(message: str) -> None:
    print(f"{LOG_PREFIX}: {message}", file=sys.stderr, flush=True)


def status_of(exc: BaseException) -> int | None:
    """The HTTP status of an azure-core error, or None for anything that is not an HTTP failure.

    Read by attribute rather than by exception class so the decision logic stays free of SDK
    imports and can be tested with plain fakes."""
    status = getattr(exc, "status_code", None)
    return status if isinstance(status, int) else None


def endpoint_host(endpoint: str, location: str) -> str:
    """The host the SDK wants, from the workspace's dataPlaneEndpoint.

    The SDK takes a bare host and adds https:// and the workspace path itself, while ARM reports a
    full URL, so either is accepted. Without one, the documented <region>.easm.defender.microsoft.com
    is used."""
    endpoint = (endpoint or "").strip()
    if endpoint:
        parsed = urlparse(endpoint if "://" in endpoint else f"https://{endpoint}")
        host = parsed.netloc.rsplit("@", 1)[-1]
        if host:
            return host.lower()
    region = (location or "").strip().lower().replace(" ", "")
    if not region:
        raise InputError("EASM_ENDPOINT and EASM_LOCATION are both empty, so there is no data plane host to call.")
    return f"{region}.easm.defender.microsoft.com"


def load_settings(env: Mapping[str, str]) -> Settings:
    def required(name: str) -> str:
        value = (env.get(name) or "").strip()
        if not value:
            raise InputError(f"{name} is not set. The module's terraform_data passes it in; run this script through Terraform.")
        return value

    try:
        group = json.loads(required("EASM_GROUP"))
    except json.JSONDecodeError as exc:
        raise InputError(f"EASM_GROUP is not valid JSON: {exc}") from exc
    if not isinstance(group, dict):
        raise InputError("EASM_GROUP must be a JSON object.")

    timeout_text = (env.get("EASM_READY_TIMEOUT") or "").strip() or str(DEFAULT_READY_TIMEOUT_SECONDS)
    try:
        ready_timeout = float(timeout_text)
    except ValueError as exc:
        raise InputError(f"EASM_READY_TIMEOUT must be a number of seconds, not {timeout_text!r}.") from exc
    if ready_timeout < 0:
        raise InputError("EASM_READY_TIMEOUT must not be negative.")

    return Settings(
        host=endpoint_host(env.get("EASM_ENDPOINT", ""), env.get("EASM_LOCATION", "")),
        subscription_id=required("EASM_SUBSCRIPTION_ID"),
        resource_group=required("EASM_RESOURCE_GROUP"),
        workspace=required("EASM_WORKSPACE"),
        api_version=required("EASM_API_VERSION"),
        group_name=required("EASM_GROUP_NAME"),
        group=group,
        run=(env.get("EASM_RUN") or "").strip().lower() == "true",
        client_id=(env.get("EASM_CLIENT_ID") or "").strip() or None,
        tenant_id=(env.get("EASM_TENANT_ID") or "").strip() or None,
        ready_timeout=ready_timeout,
    )


def desired_body(group: Mapping[str, Any]) -> dict[str, Any]:
    """The PUT body: the fields this module manages. tier and templateId are sent only when set, so
    the service keeps its own defaults for them."""
    body: dict[str, Any] = {
        "description": group.get("description") or "",
        "seeds": [{"kind": s["kind"], "name": s["name"]} for s in group.get("seeds") or []],
        "excludes": [{"kind": s["kind"], "name": s["name"]} for s in group.get("excludes") or []],
        "names": list(group.get("names") or []),
        "frequencyMilliseconds": int(group.get("frequencyMilliseconds") or 0),
    }
    for key in ("tier", "templateId"):
        if group.get(key):
            body[key] = group[key]
    return body


def source_key(source: Mapping[str, Any]) -> tuple[str, str]:
    kind = str(source.get("kind") or "").strip().lower()
    name = str(source.get("name") or "").strip()
    return kind, name.lower() if kind in CASE_INSENSITIVE_KINDS else name


def differences(desired: Mapping[str, Any], actual: Mapping[str, Any]) -> list[str]:
    """The managed fields where the group the data plane holds differs from the desired one.

    Seeds, excludes and names are compared as sets: their order means nothing to discovery, and the
    service does not promise to return them in the order they were sent."""
    changed = []
    if (desired.get("description") or "") != (actual.get("description") or ""):
        changed.append("description")
    for key in ("seeds", "excludes"):
        if {source_key(s) for s in desired.get(key) or []} != {source_key(s) for s in actual.get(key) or []}:
            changed.append(key)
    if set(desired.get("names") or []) != set(actual.get("names") or []):
        changed.append("names")
    if int(desired.get("frequencyMilliseconds") or 0) != int(actual.get("frequencyMilliseconds") or 0):
        changed.append("frequencyMilliseconds")
    for key in ("tier", "templateId"):
        if key in desired and str(desired[key]).lower() != str(actual.get(key) or "").lower():
            changed.append(key)
    return changed


def call_with_retry(
    what: str,
    operation: Callable[[], Any],
    *,
    retry_statuses: frozenset[int],
    deadline: float,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> Any:
    """Run operation, retrying the listed HTTP statuses with backoff until the deadline.

    Throttling and 5xx are not listed because azure-core's own retry policy already handles them."""
    delay = 5.0
    while True:
        try:
            return operation()
        except Exception as exc:
            status = status_of(exc)
            if status not in retry_statuses or clock() + delay > deadline:
                raise
            log(f"{what} returned {status}; retrying in {delay:.0f}s while the workspace or a new role assignment settles")
            sleep(delay)
            delay = min(delay * 2, 60.0)


def format_error(error: Mapping[str, Any]) -> str:
    parts = [f"{error.get('code') or 'Error'}: {error.get('message') or 'no message'}"]
    if error.get("target"):
        parts.append(f"(target {error['target']})")
    for detail in error.get("details") or []:
        parts.append(f"[{format_error(detail)}]")
    return " ".join(parts)


def reconcile(
    groups: Any,
    name: str,
    group: Mapping[str, Any],
    *,
    run: bool,
    deadline: float,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> Result:
    """Make the data plane hold the desired group: get first, then validate and put only on a gap.

    groups is the SDK's client.discovery_groups (get, validate, put and run)."""

    def retry(what: str, operation: Callable[[], Any], statuses: frozenset[int]) -> Any:
        return call_with_retry(what, operation, retry_statuses=statuses, deadline=deadline, sleep=sleep, clock=clock)

    desired = desired_body(group)

    try:
        actual = retry(f"get '{name}'", lambda: groups.get(name), READ_RETRY_STATUSES)
    except Exception as exc:
        if status_of(exc) != 404:
            raise
        actual = None

    if actual is None:
        action, changed = "created", []
    else:
        changed = differences(desired, actual)
        if not changed:
            return Result("unchanged", [], "skipped")
        action = "updated"

    verdict = retry(f"validate '{name}'", lambda: groups.validate(name, desired), WRITE_RETRY_STATUSES)
    error = (verdict or {}).get("error") if isinstance(verdict, Mapping) else None
    if error:
        raise ValidationFailed(format_error(error))

    retry(f"put '{name}'", lambda: groups.put(name, desired), WRITE_RETRY_STATUSES)

    if not run:
        return Result(action, changed, "not requested")
    retry(f"run '{name}'", lambda: groups.run(name), WRITE_RETRY_STATUSES)
    return Result(action, changed, "started")


def credential(client_id: str | None, tenant_id: str | None) -> Any:
    """DefaultAzureCredential cut down to managed identity: workload identity federation and the
    managed identity endpoint stay on, every user, developer tool and secret credential is off.

    Workload identity is left out when there is no federated token file, so the chain holds only
    credentials that can actually be tried (azure-identity would otherwise add a placeholder for it)."""
    from azure.identity import DefaultAzureCredential

    return DefaultAzureCredential(
        exclude_workload_identity_credential=not os.environ.get("AZURE_FEDERATED_TOKEN_FILE"),
        exclude_environment_credential=True,
        exclude_shared_token_cache_credential=True,
        exclude_visual_studio_code_credential=True,
        exclude_cli_credential=True,
        exclude_powershell_credential=True,
        exclude_developer_cli_credential=True,
        exclude_interactive_browser_credential=True,
        exclude_broker_credential=True,
        managed_identity_client_id=client_id,
        workload_identity_client_id=client_id,
        workload_identity_tenant_id=tenant_id,
    )


def build_client(settings: Settings) -> Any:
    from azure.defender.easm import EasmClient

    return EasmClient(
        settings.host,
        settings.resource_group,
        settings.subscription_id,
        settings.workspace,
        credential(settings.client_id, settings.tenant_id),
        api_version=settings.api_version,
    )


def describe_failure(exc: BaseException) -> str:
    status = status_of(exc)
    message = getattr(exc, "message", None) or str(exc) or type(exc).__name__
    if status in (401, 403):
        return (
            f"{status}: {message}. The identity signed in but may not use this workspace's data plane: "
            "give it Contributor (or Owner) on the workspace, as Microsoft documents for the EASM data plane."
        )
    if status is None and type(exc).__name__ in ("ClientAuthenticationError", "CredentialUnavailableError"):
        return (
            f"{message}. No managed identity or workload identity was available. This script never uses "
            "az login or any user sign-in: run it where a managed identity is reachable, or set "
            "AZURE_FEDERATED_TOKEN_FILE, AZURE_CLIENT_ID and AZURE_TENANT_ID for workload identity federation."
        )
    return f"{status}: {message}" if status else message


def main(env: Mapping[str, str] | None = None, client_factory: Callable[[Settings], Any] = build_client) -> int:
    env = os.environ if env is None else env
    try:
        settings = load_settings(env)
    except InputError as exc:
        log(f"error: {exc}")
        return 2

    # A machine-wide AZURE_TOKEN_CREDENTIALS could narrow DefaultAzureCredential to a developer
    # credential that the exclusions above are meant to rule out, so it is not honoured here.
    if os.environ.pop("AZURE_TOKEN_CREDENTIALS", None) is not None:
        log("ignoring AZURE_TOKEN_CREDENTIALS: this script signs in with a managed identity only")

    try:
        client = client_factory(settings)
    except ImportError as exc:
        log(
            f"error: {exc}. The python runner needs the packages pinned at the top of scripts/easm.py "
            "installed for that interpreter; the uv runner installs them itself."
        )
        return 2

    log(
        f"discovery group '{settings.group_name}' in workspace '{settings.workspace}' "
        f"at {settings.host} (api-version {settings.api_version})"
    )
    deadline = time.monotonic() + settings.ready_timeout
    try:
        result = reconcile(client.discovery_groups, settings.group_name, settings.group, run=settings.run, deadline=deadline)
    except ValidationFailed as exc:
        log(f"error: the data plane rejected discovery group '{settings.group_name}': {exc}")
        return 1
    except Exception as exc:  # noqa: BLE001 - the top level: every failure becomes a logged exit code for Terraform
        log(f"error: discovery group '{settings.group_name}' failed: {describe_failure(exc)}")
        return 1

    changed = f" ({', '.join(result.changed)} changed)" if result.changed else ""
    log(f"discovery group '{settings.group_name}' {result.action}{changed}; discovery run {result.run}")
    print(json.dumps({"group": settings.group_name, "action": result.action, "changed": result.changed, "run": result.run}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
