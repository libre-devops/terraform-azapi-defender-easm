# Plan-time tests with a mocked azapi provider: no cloud, no credentials, nothing billed.
#   terraform init -backend=false && terraform test
#
# They pin the pass-ids interface, the api-version variables, the provider registration modes, the
# label and discovery group bodies, and every input validation. The discovery group script itself is
# exercised by discovery_group_script.tftest.hcl and tests/python.
#
# Needs Terraform 1.11 or later to run (override_during); consuming the module does not.

mock_provider "azapi" {
  # The checks in checks.tf read the workspace's computed output. Supplying it during plan lets them
  # evaluate here instead of failing as "known after apply".
  override_during = plan

  mock_resource "azapi_resource" {
    defaults = {
      # Labels take the workspace's id as parent_id, which azapi checks is a resource id.
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001/providers/Microsoft.Easm/workspaces/easm-ldo-euw-tst-001"
      output = {
        data_plane_endpoint = "https://westeurope.easm.defender.microsoft.com/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001/workspaces/easm-ldo-euw-tst-001"
        provisioning_state  = "Succeeded"
      }
    }
  }

  mock_data "azapi_client_config" {
    defaults = {
      tenant_id       = "11111111-1111-1111-1111-111111111111"
      subscription_id = "00000000-0000-0000-0000-000000000000"
    }
  }

  # Serves the provider registration read. Runs that need another state override it.
  mock_data "azapi_resource_action" {
    defaults = {
      output = {
        registration_state = "Registered"
      }
    }
  }
}

variables {
  name              = "easm-ldo-euw-tst-001"
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001"
  location          = "westeurope"
  tags              = { environment = "tst" }
}

# --- the workspace ---------------------------------------------------------------------------

run "workspace_follows_the_pass_ids_standard" {
  command = plan

  assert {
    condition     = azapi_resource.this.parent_id == var.resource_group_id
    error_message = "The workspace is created in the resource group passed by id."
  }

  assert {
    condition     = azapi_resource.this.type == "Microsoft.Easm/workspaces@2023-04-01-preview"
    error_message = "The workspace uses Microsoft.Easm/workspaces at the default api-version."
  }

  assert {
    condition     = azapi_resource.this.location == "westeurope" && azapi_resource.this.tags["environment"] == "tst"
    error_message = "location and tags are passed through."
  }

  assert {
    condition     = jsonencode(azapi_resource.this.body) == jsonencode({ properties = {} })
    error_message = "The workspace body is an empty properties object: the workspace has no settable properties."
  }

  assert {
    condition     = output.location == "westeurope" && output.workspace_name == "easm-ldo-euw-tst-001"
    error_message = "location and workspace_name are output."
  }
}

run "display_name_regions_are_normalised" {
  command = plan

  variables {
    location = "North Europe"
  }

  override_resource {
    target          = azapi_resource.this
    override_during = plan
    values = {
      output = {
        data_plane_endpoint = "https://northeurope.easm.defender.microsoft.com"
        provisioning_state  = "Succeeded"
      }
    }
  }

  assert {
    condition     = azapi_resource.this.location == "northeurope"
    error_message = "A display name such as North Europe becomes northeurope."
  }
}

# --- checks ----------------------------------------------------------------------------------

run "warns_when_the_data_plane_is_in_another_region" {
  command = plan

  override_resource {
    target          = azapi_resource.this
    override_during = plan
    values = {
      output = {
        data_plane_endpoint = "https://eastus.easm.defender.microsoft.com"
        provisioning_state  = "Succeeded"
      }
    }
  }

  expect_failures = [check.data_plane_endpoint_in_workspace_region]
}

run "warns_when_the_workspace_did_not_finish_provisioning" {
  command = plan

  override_resource {
    target          = azapi_resource.this
    override_during = plan
    values = {
      output = {
        data_plane_endpoint = "https://westeurope.easm.defender.microsoft.com"
        provisioning_state  = "Failed"
      }
    }
  }

  expect_failures = [check.workspace_provisioned]
}

run "warns_when_arm_reports_no_data_plane_endpoint_for_discovery_groups" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "domain", name = "contoso.com" }] } }
  }

  override_resource {
    target          = azapi_resource.this
    override_during = plan
    values = {
      output = {
        data_plane_endpoint = null
        provisioning_state  = "Succeeded"
      }
    }
  }

  expect_failures = [check.data_plane_endpoint_reported]
}

run "uk_south_is_not_an_easm_region" {
  command = plan

  variables {
    location = "uksouth"
  }

  expect_failures = [var.location]
}

run "api_versions_are_variables" {
  command = plan

  variables {
    workspace_api_version          = "2099-01-01-preview"
    label_api_version              = "2099-02-01-preview"
    resource_provider_api_version  = "2099-03-01"
    resource_provider_registration = "register"
    data_plane_api_version         = "2099-04-01-preview"
    schema_validation_enabled      = false
    labels                         = { approved = {} }
    discovery_groups = {
      contoso = { seeds = [{ kind = "domain", name = "contoso.com" }] }
    }
  }

  assert {
    condition     = azapi_resource.this.type == "Microsoft.Easm/workspaces@2099-01-01-preview"
    error_message = "workspace_api_version sets the workspace's api-version."
  }

  assert {
    condition     = !azapi_resource.this.schema_validation_enabled && !azapi_resource.label["approved"].schema_validation_enabled
    error_message = "schema_validation_enabled = false reaches the workspace and the labels."
  }

  assert {
    condition     = azapi_resource.label["approved"].type == "Microsoft.Easm/workspaces/labels@2099-02-01-preview"
    error_message = "label_api_version sets the labels' api-version."
  }

  assert {
    condition     = azapi_resource_action.register_resource_provider[0].type == "Microsoft.Resources/providers@2099-03-01"
    error_message = "resource_provider_api_version sets the providers api-version."
  }

  assert {
    condition     = terraform_data.discovery_group["contoso"].triggers_replace.api_version == "2099-04-01-preview"
    error_message = "data_plane_api_version reaches the discovery group script, and changing it reruns the script."
  }
}

run "the_older_known_api_version_validates" {
  command = plan

  variables {
    workspace_api_version = "2022-04-01-preview"
    label_api_version     = "2022-04-01-preview"
    labels                = { approved = { color = "green" } }
  }

  assert {
    condition     = azapi_resource.this.schema_validation_enabled && azapi_resource.label["approved"].schema_validation_enabled
    error_message = "Schema validation stays on by default, and both versions azapi embeds pass it."
  }
}

run "retries_can_be_turned_off" {
  command = plan

  variables {
    retry_error_message_regex = null
  }

  assert {
    condition     = azapi_resource.this.retry == null
    error_message = "retry_error_message_regex = null leaves azapi's retry unset."
  }
}

run "retries_cover_provider_registration_by_default" {
  command = plan

  assert {
    condition     = contains(azapi_resource.this.retry.error_message_regex, "(?i)MissingSubscriptionRegistration")
    error_message = "The workspace retries while a provider registration settles."
  }
}

# --- the resource provider -------------------------------------------------------------------

run "check_mode_reads_the_provider_and_passes_when_registered" {
  command = plan

  assert {
    condition     = data.azapi_resource_action.resource_provider[0].resource_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Easm"
    error_message = "The check reads Microsoft.Easm on the workspace's subscription, parsed from resource_group_id."
  }

  assert {
    condition     = output.resource_provider_registration_state == "Registered"
    error_message = "The state read at plan is output."
  }

  assert {
    condition     = length(azapi_resource_action.register_resource_provider) == 0
    error_message = "check never registers anything."
  }
}

run "check_mode_stops_an_unregistered_subscription_at_plan" {
  command = plan

  override_data {
    target = data.azapi_resource_action.resource_provider[0]
    values = {
      output = {
        registration_state = "NotRegistered"
      }
    }
  }

  expect_failures = [azapi_resource.this]
}

run "check_mode_stops_while_registration_is_still_in_progress" {
  command = plan

  override_data {
    target = data.azapi_resource_action.resource_provider[0]
    values = {
      output = {
        registration_state = "Registering"
      }
    }
  }

  expect_failures = [azapi_resource.this]
}

run "register_mode_registers_and_reads_nothing" {
  command = plan

  variables {
    resource_provider_registration = "register"
  }

  assert {
    condition     = length(data.azapi_resource_action.resource_provider) == 0
    error_message = "register does not read the state first."
  }

  assert {
    condition     = azapi_resource_action.register_resource_provider[0].action == "register" && azapi_resource_action.register_resource_provider[0].method == "POST"
    error_message = "register POSTs the register action."
  }

  assert {
    condition     = azapi_resource_action.register_resource_provider[0].resource_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Easm"
    error_message = "register targets Microsoft.Easm on the workspace's subscription."
  }
}

run "skip_mode_neither_reads_nor_registers" {
  command = plan

  variables {
    resource_provider_registration = "skip"
  }

  assert {
    condition     = length(data.azapi_resource_action.resource_provider) == 0 && length(azapi_resource_action.register_resource_provider) == 0
    error_message = "skip leaves the provider alone."
  }

  assert {
    condition     = output.resource_provider_registration_state == null
    error_message = "skip reports no state."
  }
}

# --- labels ----------------------------------------------------------------------------------

run "labels_default_their_display_name_and_omit_an_unset_colour" {
  command = plan

  variables {
    labels = {
      approved = {}
      external = { display_name = "Third party", color = "blue" }
    }
  }

  assert {
    condition     = jsonencode(azapi_resource.label["approved"].body) == jsonencode({ properties = { displayName = "approved" } })
    error_message = "display_name defaults to the key, and a null colour is left out of the body."
  }

  assert {
    condition     = jsonencode(azapi_resource.label["external"].body) == jsonencode({ properties = { color = "blue", displayName = "Third party" } })
    error_message = "display_name and colour are passed through when set."
  }
}

# --- discovery groups ------------------------------------------------------------------------

run "discovery_group_body_is_in_the_data_planes_field_names" {
  command = plan

  variables {
    discovery_groups = {
      contoso = {
        description = "Contoso estate"
        seeds       = [{ kind = "domain", name = " contoso.com " }, { kind = "ipBlock", name = "203.0.113.0/24" }]
        excludes    = [{ kind = "host", name = "test.contoso.com" }]
        names       = ["Contoso"]
      }
    }
  }

  assert {
    condition = jsonencode(output.discovery_groups["contoso"].body) == jsonencode({
      description           = "Contoso estate"
      excludes              = [{ kind = "host", name = "test.contoso.com" }]
      frequencyMilliseconds = 604800000
      names                 = ["Contoso"]
      seeds                 = [{ kind = "domain", name = "contoso.com" }, { kind = "ipBlock", name = "203.0.113.0/24" }]
    })
    error_message = "The body uses the data plane's names, trims seed names, defaults to weekly, and leaves out unset tier and templateId."
  }

  assert {
    condition     = output.discovery_groups["contoso"].run == false
    error_message = "No discovery run is started unless asked for: discovery builds the inventory EASM bills for."
  }

  assert {
    condition     = terraform_data.discovery_group["contoso"].triggers_replace.group == output.discovery_groups["contoso"].body
    error_message = "A change to the group's body reruns the script."
  }
}

run "tier_template_and_run_are_passed_through" {
  command = plan

  variables {
    discovery_groups = {
      templated = { template_id = "12345", tier = "advanced", run = true, frequency_milliseconds = 0 }
    }
  }

  assert {
    condition     = output.discovery_groups["templated"].body.templateId == "12345" && output.discovery_groups["templated"].body.tier == "advanced"
    error_message = "tier and template_id are sent when set."
  }

  assert {
    condition     = output.discovery_groups["templated"].run && output.discovery_groups["templated"].body.frequencyMilliseconds == 0
    error_message = "run and frequency_milliseconds are passed through."
  }
}

run "no_discovery_groups_means_no_script" {
  command = plan

  assert {
    condition     = length(terraform_data.discovery_group) == 0
    error_message = "Without discovery groups nothing runs on the data plane."
  }
}

# --- validations -----------------------------------------------------------------------------

run "resource_group_id_must_be_a_resource_group" {
  command = plan

  variables {
    resource_group_id = "/subscriptions/0/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/x"
  }

  expect_failures = [var.resource_group_id]
}

run "name_must_be_url_safe" {
  command = plan

  variables {
    name = "easm workspace"
  }

  expect_failures = [var.name]
}

run "seed_kind_must_be_one_the_data_plane_knows" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "url", name = "https://contoso.com" }] } }
  }

  expect_failures = [var.discovery_groups]
}

run "seed_kind_is_case_sensitive_like_the_api" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "ipblock", name = "203.0.113.0/24" }] } }
  }

  expect_failures = [var.discovery_groups]
}

run "a_group_needs_seeds_or_a_template" {
  command = plan

  variables {
    discovery_groups = { empty = {} }
  }

  expect_failures = [var.discovery_groups]
}

run "duplicate_seeds_are_refused_regardless_of_case" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "domain", name = "contoso.com" }, { kind = "domain", name = "Contoso.COM" }] } }
  }

  expect_failures = [var.discovery_groups]
}

run "seed_names_must_not_be_blank" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "domain", name = "  " }] } }
  }

  expect_failures = [var.discovery_groups]
}

run "frequency_must_be_whole_milliseconds" {
  command = plan

  variables {
    discovery_groups = { contoso = { seeds = [{ kind = "domain", name = "contoso.com" }], frequency_milliseconds = 1.5 } }
  }

  expect_failures = [var.discovery_groups]
}

run "group_names_must_be_url_safe" {
  command = plan

  variables {
    discovery_groups = { "a/b" = { seeds = [{ kind = "domain", name = "contoso.com" }] } }
  }

  expect_failures = [var.discovery_groups]
}

run "label_names_must_be_url_safe" {
  command = plan

  variables {
    labels = { "a/b" = {} }
  }

  expect_failures = [var.labels]
}

run "runner_must_be_uv_or_python" {
  command = plan

  variables {
    discovery_group_script = { runner = "pip" }
  }

  expect_failures = [var.discovery_group_script]
}

run "ready_timeout_must_not_be_negative" {
  command = plan

  variables {
    discovery_group_script = { ready_timeout_seconds = -1 }
  }

  expect_failures = [var.discovery_group_script]
}

run "managed_identity_client_id_must_be_a_guid" {
  command = plan

  variables {
    managed_identity_client_id = "my-identity"
  }

  expect_failures = [var.managed_identity_client_id]
}

run "registration_mode_is_constrained" {
  command = plan

  variables {
    resource_provider_registration = "always"
  }

  expect_failures = [var.resource_provider_registration]
}

run "workspace_api_version_must_be_an_api_version" {
  command = plan

  variables {
    workspace_api_version = "latest"
  }

  expect_failures = [var.workspace_api_version]
}

run "label_api_version_must_be_an_api_version" {
  command = plan

  variables {
    label_api_version = "v1"
  }

  expect_failures = [var.label_api_version]
}

run "resource_provider_api_version_must_be_an_api_version" {
  command = plan

  variables {
    resource_provider_api_version = "2021"
  }

  expect_failures = [var.resource_provider_api_version]
}

run "data_plane_api_version_must_be_an_api_version" {
  command = plan

  variables {
    data_plane_api_version = "preview"
  }

  expect_failures = [var.data_plane_api_version]
}
