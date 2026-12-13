variable "data_plane_api_version" {
  description = <<DESC
api-version for the EASM data plane calls the discovery group script makes. Defaults to the version
the azure-defender-easm SDK (1.0.0b1, its only release) is generated against. The SDK sends whatever
is set here, so a newer version can be tried from the root module without a module release.
DESC
  type        = string
  default     = "2022-11-01-preview"

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(-preview)?$", var.data_plane_api_version))
    error_message = "data_plane_api_version must be an api-version such as 2022-11-01-preview."
  }
}

variable "discovery_group_script" {
  description = <<DESC
How the discovery group script runs on the machine running Terraform.

- runner: "uv" (the default) runs scripts/easm.py with a pinned uv, downloaded and checksum-checked
  when it is not already on PATH, which installs the SDK from the committed lock with hash checks and
  brings its own Python if the machine has none at 3.10 or later. It needs outbound HTTPS to GitHub
  and PyPI. "python" runs the script with python_command instead, which must already have the
  packages pinned at the top of scripts/easm.py: for agent images built with them, or no internet.
- python_command: the interpreter for the "python" runner.
- ready_timeout_seconds: how long the script keeps retrying 401, 403, 404 and 409 answers while a new
  workspace's data plane or a new role assignment settles, before it fails.
DESC
  type = object({
    runner                = optional(string, "uv")
    python_command        = optional(string, "python3")
    ready_timeout_seconds = optional(number, 600)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["uv", "python"], var.discovery_group_script.runner)
    error_message = "discovery_group_script.runner must be uv or python."
  }

  validation {
    condition     = length(trimspace(var.discovery_group_script.python_command)) > 0
    error_message = "discovery_group_script.python_command must not be empty."
  }

  validation {
    condition     = var.discovery_group_script.ready_timeout_seconds >= 0
    error_message = "discovery_group_script.ready_timeout_seconds must not be negative."
  }
}

variable "discovery_groups" {
  description = <<DESC
Discovery groups to create on the workspace's data plane, keyed by group name. Discovery groups are
not ARM resources, so each one is applied by scripts/easm.py through a terraform_data (see the README).
The script reads the group first and writes only when it is missing or different.

- seeds: assets you already know are yours, which discovery starts from and works outwards from
  through WHOIS, DNS, certificate and AS connections. Each is a { kind, name } pair: domain
  (example.com), host (www.example.com), ipBlock (192.0.2.0/24, a public range), as (64496),
  contact (an email address used in domain registrations) or attribute (accepted by the API but not
  documented by Microsoft). Required unless template_id is set. The README's "Seeds and discovery
  groups" section explains each kind.
- excludes: assets discovery must leave out, in the same { kind, name } form. They are neither used
  as seeds nor added to the inventory, in future runs of the group.
- names: organisation names for discovery to use alongside the seeds.
- description: free text shown in the portal.
- frequency_milliseconds: how often the service reruns the group. The default is one week
  (604800000), the portal's default and Microsoft's recommended cadence. Microsoft does not say
  whether a group that has never been run starts on this schedule by itself.
- tier: affects the discovery algorithm. Microsoft publishes no list of values; left to the service
  unless set.
- template_id: build the group from one of Microsoft's pre-built attack surfaces (a discovery
  template).
- run: start a discovery run straight after the group is created or changed. Off by default: the
  inventory discovery builds is what Defender EASM bills for once the free trial ends.
DESC
  type = map(object({
    seeds = optional(list(object({
      kind = string
      name = string
    })), [])
    excludes = optional(list(object({
      kind = string
      name = string
    })), [])
    names                  = optional(list(string), [])
    description            = optional(string, "")
    frequency_milliseconds = optional(number, 604800000)
    tier                   = optional(string)
    template_id            = optional(string)
    run                    = optional(bool, false)
  }))
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for name in keys(var.discovery_groups) : length(trimspace(name)) > 0 && !can(regex("[/\\\\?#]", name))])
    error_message = "Each discovery_groups key is a group name: not empty, and without /, \\, ? or # (it becomes part of a data plane URL)."
  }

  validation {
    condition     = alltrue([for g in values(var.discovery_groups) : length(g.seeds) > 0 || g.template_id != null])
    error_message = "Each discovery group needs at least one seed, unless it is built from a template_id."
  }

  validation {
    condition = alltrue(flatten([
      for g in values(var.discovery_groups) : [
        for s in concat(g.seeds, g.excludes) : contains(["as", "attribute", "contact", "domain", "host", "ipBlock"], s.kind)
      ]
    ]))
    error_message = "Every seed and exclude kind must be one of as, attribute, contact, domain, host or ipBlock (as the data plane spells them)."
  }

  validation {
    condition = alltrue(flatten([
      for g in values(var.discovery_groups) : [for s in concat(g.seeds, g.excludes) : length(trimspace(s.name)) > 0]
    ]))
    error_message = "Every seed and exclude needs a non-empty name."
  }

  validation {
    condition = alltrue(flatten([
      for g in values(var.discovery_groups) : [
        for list in [g.seeds, g.excludes] :
        length(distinct([for s in list : "${lower(s.kind)}|${lower(trimspace(s.name))}"])) == length(list)
      ]
    ]))
    error_message = "A discovery group lists the same seed or exclude twice (kind and name are compared without regard to case)."
  }

  validation {
    condition     = alltrue([for g in values(var.discovery_groups) : g.frequency_milliseconds >= 0 && floor(g.frequency_milliseconds) == g.frequency_milliseconds])
    error_message = "frequency_milliseconds must be a whole number of milliseconds, 0 or more."
  }

  validation {
    condition     = alltrue(flatten([for g in values(var.discovery_groups) : [for n in g.names : length(trimspace(n)) > 0]]))
    error_message = "Entries in a discovery group's names list must not be empty."
  }
}

variable "label_api_version" {
  description = "api-version for Microsoft.Easm/workspaces/labels."
  type        = string
  default     = "2023-04-01-preview"

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(-preview)?$", var.label_api_version))
    error_message = "label_api_version must be an Azure api-version such as 2023-04-01-preview."
  }
}

variable "labels" {
  description = <<DESC
Workspace labels, keyed by label name. Labels are ARM resources (Microsoft.Easm/workspaces/labels),
so unlike discovery groups they are managed directly. display_name defaults to the key. color is the
API's colour field, passed through as given and left out when null.
DESC
  type = map(object({
    display_name = optional(string)
    color        = optional(string)
  }))
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for name in keys(var.labels) : length(trimspace(name)) > 0 && !can(regex("[/\\\\?#]", name))])
    error_message = "Each labels key is a label name: not empty, and without /, \\, ? or # (it becomes part of an ARM resource id)."
  }
}

variable "location" {
  description = <<DESC
Azure region for the workspace. Defender EASM runs in a fixed set of regions, the ones listed on the
Learn page "Create a Defender EASM Azure resource" (which match the Microsoft.Easm resource
provider's own list): southcentralus, eastus, australiaeast, westus3, swedencentral, eastasia,
japaneast, westeurope, northeurope, switzerlandnorth, canadacentral, centralus, norwayeast and
francecentral. UK South is not one of them. Display names such as "West Europe" are accepted too.
DESC
  type        = string

  validation {
    condition = contains([
      "southcentralus", "eastus", "australiaeast", "westus3", "swedencentral", "eastasia", "japaneast",
      "westeurope", "northeurope", "switzerlandnorth", "canadacentral", "centralus", "norwayeast", "francecentral",
    ], lower(replace(var.location, " ", "")))
    error_message = "location must be a Defender EASM region: southcentralus, eastus, australiaeast, westus3, swedencentral, eastasia, japaneast, westeurope, northeurope, switzerlandnorth, canadacentral, centralus, norwayeast or francecentral."
  }
}

variable "managed_identity_client_id" {
  description = <<DESC
Client id of the user-assigned managed identity the discovery group script signs in as, the same
identity the azapi provider uses. Leave null for a system-assigned identity, or when the machine
already sets AZURE_CLIENT_ID for workload identity federation. The script never uses az login or any
user sign-in.
DESC
  type        = string
  default     = null

  validation {
    condition     = var.managed_identity_client_id == null || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.managed_identity_client_id))
    error_message = "managed_identity_client_id must be a client id (a GUID), or null."
  }
}

variable "name" {
  description = "Name of the Defender EASM workspace."
  type        = string

  validation {
    condition     = length(trimspace(var.name)) > 0 && !can(regex("[/\\\\?#\\s]", var.name))
    error_message = "name must not be empty, and must not contain whitespace, /, \\, ? or # (it is part of ARM and data plane URLs)."
  }
}

variable "resource_group_id" {
  description = "Resource id of the resource group to create the workspace in. The name and subscription are parsed from it (pass the rg module's ids output)."
  type        = string

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+$", var.resource_group_id))
    error_message = "resource_group_id must be a resource group id of the form /subscriptions/<sub>/resourceGroups/<name>."
  }
}

variable "resource_provider_api_version" {
  description = "api-version for Microsoft.Resources/providers, used to read and register the Microsoft.Easm resource provider."
  type        = string
  default     = "2021-04-01"

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(-preview)?$", var.resource_provider_api_version))
    error_message = "resource_provider_api_version must be an Azure api-version such as 2021-04-01."
  }
}

variable "resource_provider_registration" {
  description = <<DESC
What to do about the Microsoft.Easm resource provider, which must be registered on the subscription
before a workspace can be created.

- "check" (the default): read the registration state at plan and stop with instructions if it is not
  Registered. Registering a provider is a subscription-wide change that needs rights at subscription
  scope, which a workload identity scoped to its resource group should not have.
- "register": register it in the apply. The identity needs Microsoft.Easm/register/action on the
  subscription (Contributor or Owner there includes it). Registering is idempotent.
- "skip": neither, for an identity that cannot read the subscription's providers. Note that the azapi
  provider registers a missing provider on its own when it hits MissingSubscriptionRegistration,
  unless its skip_provider_registration is set.
DESC
  type        = string
  default     = "check"
  nullable    = false

  validation {
    condition     = contains(["check", "register", "skip"], var.resource_provider_registration)
    error_message = "resource_provider_registration must be check, register or skip."
  }
}

variable "retry_error_message_regex" {
  description = <<DESC
Regular expressions azapi retries on when the workspace, a label or the registration call fails. The
default covers the transient cases only: a provider registration that has not reached the region yet,
and throttling. Set null to turn retries off.
DESC
  type        = list(string)
  default     = ["(?i)MissingSubscriptionRegistration", "(?i)NoRegisteredProviderFound", "(?i)SubscriptionNotRegistered", "(?i)too many requests"]
}

variable "schema_validation_enabled" {
  description = <<DESC
Validate the workspace and label bodies against the schema embedded in the azapi provider at plan.
That schema only knows the api-versions the installed azapi release shipped with (2022-04-01-preview
and 2023-04-01-preview as of azapi 2.14), and azapi refuses any other. When you bump
workspace_api_version or label_api_version to a version newer than your azapi knows, either upgrade
azapi or set this to false, and ARM validates the body on the PUT instead.
DESC
  type        = bool
  default     = true
  nullable    = false
}

variable "tags" {
  description = "Tags applied to the workspace. Labels and discovery groups do not take tags."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "timeouts" {
  description = "azapi operation timeouts for the workspace, its labels and the provider registration, as durations such as \"30m\". Any left unset keep the provider's default."
  type = object({
    create = optional(string)
    read   = optional(string)
    update = optional(string)
    delete = optional(string)
  })
  default  = {}
  nullable = false
}

variable "workspace_api_version" {
  description = "api-version for Microsoft.Easm/workspaces. 2023-04-01-preview is the newest the resource provider offers; bump it here from the root module when Microsoft publishes another."
  type        = string
  default     = "2023-04-01-preview"

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(-preview)?$", var.workspace_api_version))
    error_message = "workspace_api_version must be an Azure api-version such as 2023-04-01-preview."
  }
}
