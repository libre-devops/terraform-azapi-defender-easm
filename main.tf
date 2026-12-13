# -------------------------------------------------------------------------------------------------
# Microsoft Defender External Attack Surface Management (EASM).
#
# Two planes, two mechanisms:
#
#   ARM         The workspace and its labels. azurerm has no EASM resource, so they are
#               azapi_resource against Microsoft.Easm/workspaces and Microsoft.Easm/workspaces/labels.
#   Data plane  Discovery groups and their seeds, at https://<region>.easm.defender.microsoft.com.
#               That is not ARM, and azapi's data plane resource does not cover EASM, so each group
#               is a terraform_data whose local-exec runs scripts/easm.py (the azure-defender-easm
#               SDK). The script reads the group first and writes only when it is missing or
#               different, so a rerun with nothing to change writes nothing.
# -------------------------------------------------------------------------------------------------

locals {
  # The azapi provider has no resource id parser that suits a plain resource group id, hence a regex.
  rg                  = regex("^/subscriptions/(?P<subscription_id>[^/]+)/resourceGroups/(?P<name>[^/]+)$", var.resource_group_id)
  subscription_id     = local.rg.subscription_id
  resource_group_name = local.rg.name

  # "West Europe" and "westeurope" both validate; ARM and the data plane host want the latter.
  location = lower(replace(var.location, " ", ""))

  resource_provider_id = "/subscriptions/${local.subscription_id}/providers/Microsoft.Easm"

  resource_provider_state = one(data.azapi_resource_action.resource_provider[*].output.registration_state)

  # ARM reports the data plane URL on the workspace. The script falls back to
  # <region>.easm.defender.microsoft.com when it is empty.
  data_plane_endpoint = try(azapi_resource.this.output.data_plane_endpoint, null) == null ? "" : azapi_resource.this.output.data_plane_endpoint

  retry = var.retry_error_message_regex == null ? null : { error_message_regex = var.retry_error_message_regex }

  # Each group in the data plane's own field names: exactly the body the script validates and PUTs.
  # tier and templateId are left out when unset, so the service keeps its defaults for them.
  discovery_groups = {
    for name, g in var.discovery_groups : name => {
      run = g.run
      body = merge(
        {
          description           = g.description
          seeds                 = [for s in g.seeds : { kind = s.kind, name = trimspace(s.name) }]
          excludes              = [for s in g.excludes : { kind = s.kind, name = trimspace(s.name) }]
          names                 = g.names
          frequencyMilliseconds = g.frequency_milliseconds
        },
        g.tier == null ? {} : { tier = g.tier },
        g.template_id == null ? {} : { templateId = g.template_id },
      )
    }
  }
}

# The tenant the script signs in to for workload identity federation: the same one azapi uses.
data "azapi_client_config" "current" {}

# The provider's registration state, read at plan so an unregistered subscription fails with
# instructions rather than with MissingSubscriptionRegistration halfway through an apply.
data "azapi_resource_action" "resource_provider" {
  count = var.resource_provider_registration == "check" ? 1 : 0

  type        = "Microsoft.Resources/providers@${var.resource_provider_api_version}"
  resource_id = local.resource_provider_id
  method      = "GET"

  response_export_values = {
    registration_state = "registrationState"
  }
}

# Registers Microsoft.Easm in the apply, for identities allowed to. ARM accepts a register call for a
# provider that is already registered, so this is safe to keep. Destroying it unregisters nothing.
resource "azapi_resource_action" "register_resource_provider" {
  count = var.resource_provider_registration == "register" ? 1 : 0

  type        = "Microsoft.Resources/providers@${var.resource_provider_api_version}"
  resource_id = local.resource_provider_id
  action      = "register"
  method      = "POST"

  response_export_values = {
    registration_state = "registrationState"
  }

  retry = local.retry

  timeouts {
    create = var.timeouts.create
    read   = var.timeouts.read
    update = var.timeouts.update
    delete = var.timeouts.delete
  }
}

resource "azapi_resource" "this" {
  type      = "Microsoft.Easm/workspaces@${var.workspace_api_version}"
  name      = var.name
  parent_id = var.resource_group_id
  location  = local.location
  tags      = var.tags

  # The workspace takes no settable properties: everything under properties is read-only.
  body = {
    properties = {}
  }

  response_export_values = {
    data_plane_endpoint = "properties.dataPlaneEndpoint"
    provisioning_state  = "properties.provisioningState"
  }

  schema_validation_enabled = var.schema_validation_enabled

  retry = local.retry

  timeouts {
    create = var.timeouts.create
    read   = var.timeouts.read
    update = var.timeouts.update
    delete = var.timeouts.delete
  }

  lifecycle {
    precondition {
      condition     = var.resource_provider_registration != "check" || lower(coalesce(local.resource_provider_state, "unknown")) == "registered"
      error_message = "The Microsoft.Easm resource provider is not registered on subscription ${local.subscription_id} (its state is ${coalesce(local.resource_provider_state, "unknown")}). Register it once with: az provider register --namespace Microsoft.Easm --subscription ${local.subscription_id} --wait. Or set resource_provider_registration = \"register\" if this identity may register providers on the subscription."
    }
  }

  depends_on = [azapi_resource_action.register_resource_provider]
}

resource "azapi_resource" "label" {
  for_each = var.labels

  type      = "Microsoft.Easm/workspaces/labels@${var.label_api_version}"
  name      = each.key
  parent_id = azapi_resource.this.id

  body = {
    properties = merge(
      { displayName = coalesce(each.value.display_name, each.key) },
      each.value.color == null ? {} : { color = each.value.color },
    )
  }

  schema_validation_enabled = var.schema_validation_enabled

  retry = local.retry

  timeouts {
    create = var.timeouts.create
    read   = var.timeouts.read
    update = var.timeouts.update
    delete = var.timeouts.delete
  }
}

# One per discovery group. local-exec only runs when the instance is created, so triggers_replace
# lists everything that should send the group to the data plane again: its settings, a replaced
# workspace, a moved data plane endpoint or a new api-version. The script reads the group before
# writing, so a rerun that finds the group already right writes nothing and starts no run.
#
# Destroying an instance (removing a group from the map) leaves the group in the workspace: the
# data plane is only ever written to, never deleted from. Destroying the workspace removes it.
resource "terraform_data" "discovery_group" {
  for_each = local.discovery_groups

  triggers_replace = {
    workspace_id        = azapi_resource.this.id
    data_plane_endpoint = local.data_plane_endpoint
    api_version         = var.data_plane_api_version
    group               = each.value.body
  }

  input = {
    name = each.key
    body = each.value.body
    run  = each.value.run
  }

  provisioner "local-exec" {
    command     = "${path.module}/scripts/run.sh"
    interpreter = ["bash"]
    environment = {
      EASM_ENDPOINT        = local.data_plane_endpoint
      EASM_LOCATION        = local.location
      EASM_SUBSCRIPTION_ID = local.subscription_id
      EASM_RESOURCE_GROUP  = local.resource_group_name
      EASM_WORKSPACE       = azapi_resource.this.name
      EASM_API_VERSION     = var.data_plane_api_version
      EASM_GROUP_NAME      = each.key
      EASM_GROUP           = jsonencode(each.value.body)
      EASM_RUN             = tostring(each.value.run)
      EASM_CLIENT_ID       = var.managed_identity_client_id == null ? "" : var.managed_identity_client_id
      EASM_TENANT_ID       = data.azapi_client_config.current.tenant_id
      EASM_READY_TIMEOUT   = tostring(var.discovery_group_script.ready_timeout_seconds)
      EASM_RUNNER          = var.discovery_group_script.runner
      EASM_PYTHON          = var.discovery_group_script.python_command
    }
  }
}
