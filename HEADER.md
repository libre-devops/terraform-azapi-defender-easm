<!--
  Keep the title and badges OUTSIDE the centered <div>: the Terraform Registry's markdown renderer
  does not parse markdown inside an HTML block, so a # heading or [![badge]] in the div renders as
  literal text on the registry. Only the logo (HTML) goes in the div.
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform AzAPI Defender EASM

Microsoft Defender External Attack Surface Management (EASM) as code: the workspace and its labels
through the [Azure/azapi](https://registry.terraform.io/providers/Azure/azapi/latest) provider, and
discovery groups built from a seed list through the EASM data plane.

[![CI](https://github.com/libre-devops/terraform-azapi-defender-easm/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-azapi-defender-easm/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-azapi-defender-easm?sort=semver&label=release)](https://github.com/libre-devops/terraform-azapi-defender-easm/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-azapi-defender-easm)](./LICENSE)

---

## Two planes, two mechanisms

There is no `azurerm` resource for Defender EASM, so the ARM side is azapi. The rest is not ARM at
all.

| What | Where it lives | How this module manages it |
|---|---|---|
| Workspace | ARM: `Microsoft.Easm/workspaces` | `azapi_resource` |
| Labels | ARM: `Microsoft.Easm/workspaces/labels` | `azapi_resource` |
| Discovery groups and their seeds | EASM data plane: `https://<region>.easm.defender.microsoft.com` | `terraform_data` running `scripts/easm.py` with the `azure-defender-easm` SDK |

Labels look like data plane objects, since you apply them to assets in the portal, but the label
definitions are ARM child resources of the workspace, so the module manages them directly.

Discovery groups are not ARM resources, and azapi's `azapi_data_plane_resource` does not cover EASM
(in azapi 2.14 it supports App Configuration, Key Vault, Search, Storage tables, Purview and IoT
Central). So each group is a `terraform_data` whose `local-exec` runs `scripts/easm.py`, which:

1. **Gets** the group. A 404 means it does not exist yet.
2. **Stops** if it exists and already matches: description, seeds, excludes, names, frequency, and
   tier or template when those are set. Nothing is written and no run starts.
3. **Validates** the body with the data plane's own `:validate` call, so a bad seed fails before
   anything is written.
4. **Puts** the group (create or replace).
5. **Runs** discovery, only when the group has `run = true`.

Seeds, excludes and names are compared as sets, and DNS names, email addresses, AS numbers and CIDR
blocks without regard to case, so reordering a list is not a change.

## Cost

Defender EASM starts with a 30 day free trial, then charges per billable asset (the domains, hosts
and IP addresses the data plane's billable asset report counts). Discovery is what fills the
inventory, so:

- The module starts a discovery run only when a group sets `run = true`. Each group also carries
  `frequency_milliseconds`, the service's own schedule for rerunning it (weekly by default).
  Microsoft does not say whether a group that has never been run starts on that schedule by
  itself, so treat creating a discovery group as possibly starting discovery, and check the group's
  run history in the portal after the first apply.
- Nothing in this repository creates a workspace by itself. CI runs offline gates only (there is no
  live self-test job and no deploy workflow), and `just apply` and `just e2e` refuse to run unless
  `EASM_ACCEPT_BILLING=yes` is set. Destroy what you apply.

## Usage

```hcl
module "rg" {
  source  = "libre-devops/rg/azurerm"
  version = "~> 5.0"

  resource_groups = [{ name = local.rg_name, location = local.location, tags = module.tags.tags }]
}

module "defender_easm" {
  source  = "libre-devops/defender-easm/azapi"
  version = "~> 4.0"

  name              = local.easm_name
  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  managed_identity_client_id = var.managed_identity_client_id

  labels = {
    approved = { display_name = "Approved", color = "green" }
  }

  discovery_groups = {
    estate = {
      seeds = var.seeds
      run   = var.run_discovery
    }
  }
}
```

See [`examples/complete`](./examples/complete) for a full call.

## Seeds and discovery groups

A **seed** is an asset you already know belongs to your organisation, such as a domain, a host or an
IP block. Defender EASM starts discovery from it. Discovery works outwards from each seed, following
public connections, and then repeats from whatever it finds:

- **WHOIS**: other domains with the same registrant email address or organisation, or the same name
  servers.
- **DNS**: hosts seen on your domains, other domains that resolve into the same IP blocks, and your
  mail servers.
- **TLS certificates**: other hosts presenting the same certificate.
- **Autonomous systems**: other IP blocks in the same AS as your hosts.

At each step it decides whether a connection is strong enough to add the asset to your inventory
as **Approved**. Weaker matches are left as **Candidate** or **Requires Investigation** for someone
to review. Microsoft describes it as running "until it reaches the edge of your organization's
management responsibility". Two things follow:

- More seeds means a wider pool of assets, and so a bigger inventory to review and, after the
  trial, to pay for.
- Seeds that lead into shared infrastructure (a hosting provider's IP range, a shared name server,
  a SaaS provider's domain) pull in assets that belong to other people. Seed only what is yours, and
  use excludes for what is not.

A **discovery group** is a named set of seeds with its own schedule; each key in `discovery_groups`
is one. Microsoft suggests one group per team, business unit, brand or subsidiary.

### Seed kinds

Each seed is a `{ kind, name }` pair. `kind` is spelled the way the data plane spells it, and the
module refuses any other value at plan.

| `kind` | What it is | Portal name | Example `name` |
|---|---|---|---|
| `domain` | A registered domain | Domains | `example.com` |
| `host` | A fully qualified host name | Hosts | `www.example.com` |
| `ipBlock` | A public IP range, given from its network address | IP blocks | `192.0.2.0/24` |
| `as` | An autonomous system number, digits only | ASNs | `64496` |
| `contact` | An email address used in domain registrations (WHOIS) | Email contacts | `hostmaster@example.com` |
| `attribute` | Not documented by Microsoft (see below) | | |

The examples are documentation values (RFC 2606, RFC 5737 and RFC 5398), not real assets. Notes:

- **IP blocks**: Microsoft asks for the block's network address (the start of the range), and
  private ranges cannot be seeds. Microsoft does not show the notation itself. This module has not
  yet run against a live workspace, so the data plane's `:validate` call is the final word: the
  script runs it before writing, and a seed it rejects fails the apply with nothing written.
- **`as` and `contact`**: the formats come from Microsoft's own API examples (`12345` and an email
  address).
- **`attribute`**: the API accepts it, but neither the API reference nor Microsoft Learn says what
  it holds. The portal also accepts WHOIS organisations and certificate common names as seeds, and
  the API has no other kind for those, so `attribute` probably covers them. That is unconfirmed.
  Unlike the other kinds, `attribute` names are compared case-sensitively.

### The other settings of a group

- **`excludes`**: assets discovery must leave out, in the same `{ kind, name }` form. An excluded
  asset is not used as a seed and is not added to the inventory. Microsoft's example is a subsidiary
  connected to your central infrastructure that does not belong to you. Excludes apply to the
  group's future runs only, and do not remove assets an earlier run found.
- **`names`**: organisation names for discovery to use alongside the seeds. The API describes this
  field only as "the list of names used for the disco group runs". The portal accepts organisation
  names as seeds, and Microsoft's pre-built attack surfaces fill this field with the organisation's
  names, which is the best guide to what belongs here.
- **`template_id`**: builds the group from one of Microsoft's pre-built attack surfaces, the
  organisations Microsoft has already mapped. In the portal you find these by searching for your
  organisation on the Getting Started page. The API lists them per workspace as discovery
  templates (`GET .../discoTemplates`), each with an id, names and seeds. Microsoft recommends
  starting from your organisation's pre-built attack surface, if it has one, before running custom
  discovery. A group with a `template_id` needs no seeds of its own; if you give both, both are sent
  and the service decides.
- **`frequency_milliseconds`**: how often the service reruns the group. The default, 604800000
  (seven days), matches the portal's default and Microsoft's recommended weekly cadence. See Cost
  for the open question about groups that have never been run.
- **`tier`**: the API says only that it "will affect the algorithm used for the disco runs".
  Microsoft's one example uses `advanced`, and no list of values is published, so the module leaves
  it to the service unless you set it.
- **`run`**: start a discovery run as soon as the group is created or changed. Off by default.

```hcl
discovery_groups = {
  web-estate = {
    description = "Public web estate"
    seeds = [
      { kind = "domain", name = "example.com" },
      { kind = "ipBlock", name = "192.0.2.0/24" },
      { kind = "as", name = "64496" },
      { kind = "contact", name = "hostmaster@example.com" },
    ]
    excludes = [
      { kind = "host", name = "shop.example.com" }, # run by a third party
    ]
    names = ["Example Ltd"]
    run   = false
  }
}
```

## Before you apply

- **Region.** Defender EASM runs in southcentralus, eastus, australiaeast, westus3, swedencentral,
  eastasia, japaneast, westeurope, northeurope, switzerlandnorth, canadacentral, centralus,
  norwayeast and francecentral: the list on the Learn page
  [Create a Defender EASM Azure resource](https://learn.microsoft.com/en-us/azure/external-attack-surface-management/deploying-the-defender-easm-azure-resource),
  which matches the resource provider's own. UK South is not one of them. The module refuses any
  other region at plan.
- **Resource provider.** Microsoft.Easm must be registered on the subscription.
  `resource_provider_registration` decides what the module does about it:
  - `check` (default) reads the state at plan and stops with the `az provider register` command if it
    is not `Registered`. Registering is a subscription-wide change, so by default the module leaves
    it to someone with rights at subscription scope.
  - `register` registers it in the apply. The identity needs `Microsoft.Easm/register/action` on the
    subscription.
  - `skip` does neither, for an identity that cannot read the subscription's providers. azapi itself
    registers a missing provider when it meets `MissingSubscriptionRegistration`, unless its
    `skip_provider_registration` is set.
- **Identity: managed identity only.** The examples configure both providers with `use_msi = true`
  and `use_cli = false`. The script uses `DefaultAzureCredential` cut down to
  `WorkloadIdentityCredential` (when `AZURE_FEDERATED_TOKEN_FILE` is set) and
  `ManagedIdentityCredential`. Every user, developer tool and secret based credential is excluded,
  and a machine-wide `AZURE_TOKEN_CREDENTIALS` is ignored, so it can never fall back to whoever last
  ran `az login`. Set `managed_identity_client_id` for a user-assigned identity.
- **Permissions.** Creating the workspace and labels needs Contributor, Microsoft's stated
  prerequisite (the resource group is the natural scope). The data plane checks the same identity,
  and Microsoft documents Contributor or Owner for working with an EASM resource. The discovery
  group operations do exist as data actions (`Microsoft.Easm/workspaces/discoGroups/read`, `write`,
  `delete`, `run/action` and `validate/action`), but no built-in role grants them, so a custom role
  is the least privilege route. That route has not been tested with this module.
- **Where the script runs.** On the machine running Terraform, through `scripts/run.sh`. With the
  default `uv` runner it uses uv 0.13.13 from `PATH`, or downloads that release from GitHub once and
  checks it against the SHA-256 recorded in `run.sh`. uv then installs the SDK from the committed
  `scripts/easm.py.lock`, which pins every package and its hash (`uv run --locked --script`), and
  fetches a Python if the machine has none at 3.10 or later. That needs outbound HTTPS to github.com
  and pypi.org, plus bash, `curl` or `wget`, `tar`, and `sha256sum` or `shasum`. It exists because
  hosted HCP Terraform workers have no package manager. On agent images that already carry the
  packages, or have no internet access, set `discovery_group_script = { runner = "python" }`.

## What Terraform tracks for a discovery group, and what it does not

- `local-exec` runs only when the group's `terraform_data` is created. It is replaced, and so the
  script reruns, when the group's body, the workspace, the data plane endpoint or
  `data_plane_api_version` changes. The script reads before it writes, so a rerun that finds the
  group already right changes nothing.
- Drift is not detected. A group edited in the portal is put back the next time its settings change
  in Terraform, or when you replace the instance yourself:
  `terraform apply -replace='module.defender_easm.terraform_data.discovery_group["estate"]'`.
- Removing a group from the map, or renaming its key, leaves the old group in the workspace: the
  module writes to the data plane and never deletes from it. Remove it in the portal. Destroying the
  workspace removes everything in it.

## API versions

Every api-version is a variable, so a root module can move one without waiting for a module release.

| Variable | Default | Used for |
|---|---|---|
| `workspace_api_version` | `2023-04-01-preview` | `Microsoft.Easm/workspaces` |
| `label_api_version` | `2023-04-01-preview` | `Microsoft.Easm/workspaces/labels` |
| `resource_provider_api_version` | `2021-04-01` | `Microsoft.Resources/providers` (the check and the register call) |
| `data_plane_api_version` | `2022-11-01-preview` | Discovery group calls, sent by the SDK |

azapi validates bodies at plan against a schema embedded in the provider, and that schema only
knows the api-versions its release shipped with: for Microsoft.Easm, `2022-04-01-preview` and
`2023-04-01-preview` in azapi 2.14. Any other version is refused at plan. When you move to one your
azapi does not know, upgrade azapi or set `schema_validation_enabled = false`, and ARM validates the
body on the PUT instead.

`data_plane_api_version` defaults to the version the SDK (`azure-defender-easm` 1.0.0b1, its only
release) was generated against. The data plane offers newer ones (`2024-03-01-preview`,
`2024-10-01-preview`) and the SDK sends whatever is set, but the module has only been built against
the default.

## What the module enforces

At plan: the region, the resource group id, URL-safe workspace, label and group names, api-version
shapes, seed and exclude kinds as the data plane spells them, at least one seed per group unless it
uses a template, no seed or exclude listed twice (ignoring case), whole milliseconds for the
frequency, the runner, and a GUID for the client id. A precondition stops the plan when
Microsoft.Easm is not registered (in `check` mode). Three `check` blocks warn after plan and apply:
when the workspace has not finished provisioning, when ARM reports no data plane endpoint for a
workspace with discovery groups, and when the endpoint is in a different region from the workspace.

## HCP Terraform Stacks

This version targets plain Terraform: the CLI, HCP Terraform workspaces and agents. In Stacks the
workload identity token reaches a component as an ephemeral value. It can be handed to the script
through `local-exec`, but Terraform then hides all of that provisioner's output, errors included
(seen on Terraform 1.16.1). Stacks support therefore needs another way to surface the script's log,
and is left for a later release.

## Developing

Local work needs **PowerShell 7+** and **[`just`](https://github.com/casey/just)**, because the recipes
wrap the [LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers)
PowerShell module, and **[uv](https://docs.astral.sh/uv/)** for the script recipes. Run `just` to list
recipes. The ones that need no cloud access:

- `just validate`: format check, validate, tflint and Trivy over the module and both examples.
- `just test`: the Terraform tests, against a mocked azapi provider. One test file applies against the
  mock, so the discovery group `terraform_data` really runs `scripts/run.sh` and `scripts/easm.py`
  against an in-memory data plane (it needs `python3`).
- `just test-python`: unit tests for `scripts/easm.py` on Python 3.10 and 3.12.
- `just lint-scripts`: shellcheck and ruff.
- `just schema-coverage`: every azapi argument is set or excluded with a reason in
  `.schema-coverage.yaml`.
- `just lock`: regenerate `scripts/easm.py.lock` after changing the packages pinned at the top of
  `easm.py`, with the uv pinned in `run.sh`.
- `just docs`: regenerate this README from `HEADER.md`.

`just plan`, `just apply`, `just destroy` and `just e2e` mirror the `libre-devops/terraform-azure`
action against the remote state; the two that apply need `EASM_ACCEPT_BILLING=yes` (see Cost).
Releasing is `just increment-release [patch|minor|major]`, and the Terraform Registry picks up the
tag.

## Security scan exceptions

This module is scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. Any waiver is a deliberate, reviewed decision, never a way to quiet a
finding that should be fixed. Waivers live in [`.trivyignore.yaml`](./.trivyignore.yaml) (the
machine-applied source of truth, passed to Trivy with `--ignorefile`) and are mirrored in the table
below so the reason is auditable.

| Trivy ID | Resource | Finding | Justification |
|----------|----------|---------|---------------|
| _None_   |          |         |               |

## Reference

The Requirements, Providers, Inputs, Outputs, and Resources below are generated by `terraform-docs`.
