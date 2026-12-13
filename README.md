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

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9.0, < 2.0.0 |
| <a name="requirement_azapi"></a> [azapi](#requirement\_azapi) | >= 2.6.1, < 3.0.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_azapi"></a> [azapi](#provider\_azapi) | >= 2.6.1, < 3.0.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [azapi_resource.label](https://registry.terraform.io/providers/Azure/azapi/latest/docs/resources/resource) | resource |
| [azapi_resource.this](https://registry.terraform.io/providers/Azure/azapi/latest/docs/resources/resource) | resource |
| [azapi_resource_action.register_resource_provider](https://registry.terraform.io/providers/Azure/azapi/latest/docs/resources/resource_action) | resource |
| [terraform_data.discovery_group](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [azapi_client_config.current](https://registry.terraform.io/providers/Azure/azapi/latest/docs/data-sources/client_config) | data source |
| [azapi_resource_action.resource_provider](https://registry.terraform.io/providers/Azure/azapi/latest/docs/data-sources/resource_action) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_data_plane_api_version"></a> [data\_plane\_api\_version](#input\_data\_plane\_api\_version) | api-version for the EASM data plane calls the discovery group script makes. Defaults to the version<br/>the azure-defender-easm SDK (1.0.0b1, its only release) is generated against. The SDK sends whatever<br/>is set here, so a newer version can be tried from the root module without a module release. | `string` | `"2022-11-01-preview"` | no |
| <a name="input_discovery_group_script"></a> [discovery\_group\_script](#input\_discovery\_group\_script) | How the discovery group script runs on the machine running Terraform.<br/><br/>- runner: "uv" (the default) runs scripts/easm.py with a pinned uv, downloaded and checksum-checked<br/>  when it is not already on PATH, which installs the SDK from the committed lock with hash checks and<br/>  brings its own Python if the machine has none at 3.10 or later. It needs outbound HTTPS to GitHub<br/>  and PyPI. "python" runs the script with python\_command instead, which must already have the<br/>  packages pinned at the top of scripts/easm.py: for agent images built with them, or no internet.<br/>- python\_command: the interpreter for the "python" runner.<br/>- ready\_timeout\_seconds: how long the script keeps retrying 401, 403, 404 and 409 answers while a new<br/>  workspace's data plane or a new role assignment settles, before it fails. | <pre>object({<br/>    runner                = optional(string, "uv")<br/>    python_command        = optional(string, "python3")<br/>    ready_timeout_seconds = optional(number, 600)<br/>  })</pre> | `{}` | no |
| <a name="input_discovery_groups"></a> [discovery\_groups](#input\_discovery\_groups) | Discovery groups to create on the workspace's data plane, keyed by group name. Discovery groups are<br/>not ARM resources, so each one is applied by scripts/easm.py through a terraform\_data (see the README).<br/>The script reads the group first and writes only when it is missing or different.<br/><br/>- seeds: assets you already know are yours, which discovery starts from and works outwards from<br/>  through WHOIS, DNS, certificate and AS connections. Each is a { kind, name } pair: domain<br/>  (example.com), host (www.example.com), ipBlock (192.0.2.0/24, a public range), as (64496),<br/>  contact (an email address used in domain registrations) or attribute (accepted by the API but not<br/>  documented by Microsoft). Required unless template\_id is set. The README's "Seeds and discovery<br/>  groups" section explains each kind.<br/>- excludes: assets discovery must leave out, in the same { kind, name } form. They are neither used<br/>  as seeds nor added to the inventory, in future runs of the group.<br/>- names: organisation names for discovery to use alongside the seeds.<br/>- description: free text shown in the portal.<br/>- frequency\_milliseconds: how often the service reruns the group. The default is one week<br/>  (604800000), the portal's default and Microsoft's recommended cadence. Microsoft does not say<br/>  whether a group that has never been run starts on this schedule by itself.<br/>- tier: affects the discovery algorithm. Microsoft publishes no list of values; left to the service<br/>  unless set.<br/>- template\_id: build the group from one of Microsoft's pre-built attack surfaces (a discovery<br/>  template).<br/>- run: start a discovery run straight after the group is created or changed. Off by default: the<br/>  inventory discovery builds is what Defender EASM bills for once the free trial ends. | <pre>map(object({<br/>    seeds = optional(list(object({<br/>      kind = string<br/>      name = string<br/>    })), [])<br/>    excludes = optional(list(object({<br/>      kind = string<br/>      name = string<br/>    })), [])<br/>    names                  = optional(list(string), [])<br/>    description            = optional(string, "")<br/>    frequency_milliseconds = optional(number, 604800000)<br/>    tier                   = optional(string)<br/>    template_id            = optional(string)<br/>    run                    = optional(bool, false)<br/>  }))</pre> | `{}` | no |
| <a name="input_label_api_version"></a> [label\_api\_version](#input\_label\_api\_version) | api-version for Microsoft.Easm/workspaces/labels. | `string` | `"2023-04-01-preview"` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Workspace labels, keyed by label name. Labels are ARM resources (Microsoft.Easm/workspaces/labels),<br/>so unlike discovery groups they are managed directly. display\_name defaults to the key. color is the<br/>API's colour field, passed through as given and left out when null. | <pre>map(object({<br/>    display_name = optional(string)<br/>    color        = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_location"></a> [location](#input\_location) | Azure region for the workspace. Defender EASM runs in a fixed set of regions, the ones listed on the<br/>Learn page "Create a Defender EASM Azure resource" (which match the Microsoft.Easm resource<br/>provider's own list): southcentralus, eastus, australiaeast, westus3, swedencentral, eastasia,<br/>japaneast, westeurope, northeurope, switzerlandnorth, canadacentral, centralus, norwayeast and<br/>francecentral. UK South is not one of them. Display names such as "West Europe" are accepted too. | `string` | n/a | yes |
| <a name="input_managed_identity_client_id"></a> [managed\_identity\_client\_id](#input\_managed\_identity\_client\_id) | Client id of the user-assigned managed identity the discovery group script signs in as, the same<br/>identity the azapi provider uses. Leave null for a system-assigned identity, or when the machine<br/>already sets AZURE\_CLIENT\_ID for workload identity federation. The script never uses az login or any<br/>user sign-in. | `string` | `null` | no |
| <a name="input_name"></a> [name](#input\_name) | Name of the Defender EASM workspace. | `string` | n/a | yes |
| <a name="input_resource_group_id"></a> [resource\_group\_id](#input\_resource\_group\_id) | Resource id of the resource group to create the workspace in. The name and subscription are parsed from it (pass the rg module's ids output). | `string` | n/a | yes |
| <a name="input_resource_provider_api_version"></a> [resource\_provider\_api\_version](#input\_resource\_provider\_api\_version) | api-version for Microsoft.Resources/providers, used to read and register the Microsoft.Easm resource provider. | `string` | `"2021-04-01"` | no |
| <a name="input_resource_provider_registration"></a> [resource\_provider\_registration](#input\_resource\_provider\_registration) | What to do about the Microsoft.Easm resource provider, which must be registered on the subscription<br/>before a workspace can be created.<br/><br/>- "check" (the default): read the registration state at plan and stop with instructions if it is not<br/>  Registered. Registering a provider is a subscription-wide change that needs rights at subscription<br/>  scope, which a workload identity scoped to its resource group should not have.<br/>- "register": register it in the apply. The identity needs Microsoft.Easm/register/action on the<br/>  subscription (Contributor or Owner there includes it). Registering is idempotent.<br/>- "skip": neither, for an identity that cannot read the subscription's providers. Note that the azapi<br/>  provider registers a missing provider on its own when it hits MissingSubscriptionRegistration,<br/>  unless its skip\_provider\_registration is set. | `string` | `"check"` | no |
| <a name="input_retry_error_message_regex"></a> [retry\_error\_message\_regex](#input\_retry\_error\_message\_regex) | Regular expressions azapi retries on when the workspace, a label or the registration call fails. The<br/>default covers the transient cases only: a provider registration that has not reached the region yet,<br/>and throttling. Set null to turn retries off. | `list(string)` | <pre>[<br/>  "(?i)MissingSubscriptionRegistration",<br/>  "(?i)NoRegisteredProviderFound",<br/>  "(?i)SubscriptionNotRegistered",<br/>  "(?i)too many requests"<br/>]</pre> | no |
| <a name="input_schema_validation_enabled"></a> [schema\_validation\_enabled](#input\_schema\_validation\_enabled) | Validate the workspace and label bodies against the schema embedded in the azapi provider at plan.<br/>That schema only knows the api-versions the installed azapi release shipped with (2022-04-01-preview<br/>and 2023-04-01-preview as of azapi 2.14), and azapi refuses any other. When you bump<br/>workspace\_api\_version or label\_api\_version to a version newer than your azapi knows, either upgrade<br/>azapi or set this to false, and ARM validates the body on the PUT instead. | `bool` | `true` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to the workspace. Labels and discovery groups do not take tags. | `map(string)` | `{}` | no |
| <a name="input_timeouts"></a> [timeouts](#input\_timeouts) | azapi operation timeouts for the workspace, its labels and the provider registration, as durations such as "30m". Any left unset keep the provider's default. | <pre>object({<br/>    create = optional(string)<br/>    read   = optional(string)<br/>    update = optional(string)<br/>    delete = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_workspace_api_version"></a> [workspace\_api\_version](#input\_workspace\_api\_version) | api-version for Microsoft.Easm/workspaces. 2023-04-01-preview is the newest the resource provider offers; bump it here from the root module when Microsoft publishes another. | `string` | `"2023-04-01-preview"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_data_plane_endpoint"></a> [data\_plane\_endpoint](#output\_data\_plane\_endpoint) | The workspace's data plane URL as ARM reports it (properties.dataPlaneEndpoint). Discovery groups, seeds and inventory live behind it. |
| <a name="output_discovery_groups"></a> [discovery\_groups](#output\_discovery\_groups) | Map of discovery group name to the body sent to the data plane (description, seeds, excludes, names, frequencyMilliseconds, and tier or templateId when set) and whether a run was requested. |
| <a name="output_label_ids"></a> [label\_ids](#output\_label\_ids) | Map of label name to its resource id. |
| <a name="output_location"></a> [location](#output\_location) | The workspace's region, normalised (for example westeurope). |
| <a name="output_resource_provider_registration_state"></a> [resource\_provider\_registration\_state](#output\_resource\_provider\_registration\_state) | The Microsoft.Easm registration state read at plan when resource\_provider\_registration is check, the state the register call returned when it is register, and null when it is skip. |
| <a name="output_tags"></a> [tags](#output\_tags) | The tags applied to the workspace. |
| <a name="output_workspace_id"></a> [workspace\_id](#output\_workspace\_id) | Resource id of the Defender EASM workspace. |
| <a name="output_workspace_name"></a> [workspace\_name](#output\_workspace\_name) | Name of the Defender EASM workspace. |
<!-- END_TF_DOCS -->
