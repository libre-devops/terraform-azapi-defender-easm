# Applies the module against a mocked azapi provider, so the discovery group terraform_data really
# runs its local-exec: scripts/run.sh with the python runner, pointed at tests/fixtures/fake-python.
# That stand-in checks every EASM_* variable Terraform hands over, then runs the real
# scripts/easm.py main() against an in-memory data plane. No cloud, no credentials, nothing billed.
#
# Needs bash and python3 on PATH (no packages: easm.py imports the Azure SDK only to build a real
# client, which the fake replaces). fake_easm.py holds the expected values, so keep them in step
# with the variables and mocks below.

mock_provider "azapi" {
  mock_data "azapi_client_config" {
    defaults = {
      tenant_id       = "11111111-1111-1111-1111-111111111111"
      subscription_id = "00000000-0000-0000-0000-000000000000"
    }
  }

  mock_data "azapi_resource_action" {
    defaults = {
      output = {
        registration_state = "Registered"
      }
    }
  }

  mock_resource "azapi_resource" {
    defaults = {
      output = {
        data_plane_endpoint = "https://westeurope.easm.defender.microsoft.com/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001/workspaces/easm-ldo-euw-tst-001"
        provisioning_state  = "Succeeded"
      }
    }
  }
}

variables {
  name                       = "easm-ldo-euw-tst-001"
  resource_group_id          = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001"
  location                   = "westeurope"
  managed_identity_client_id = "22222222-2222-2222-2222-222222222222"
  data_plane_api_version     = "2022-11-01-preview"

  discovery_group_script = {
    runner                = "python"
    python_command        = "tests/fixtures/fake-python"
    ready_timeout_seconds = 5
  }

  discovery_groups = {
    contoso = {
      description = "Contoso estate"
      seeds       = [{ kind = "domain", name = "contoso.com" }, { kind = "host", name = "www.contoso.com" }]
      excludes    = [{ kind = "host", name = "test.contoso.com" }]
      names       = ["Contoso"]
      run         = true
    }
    fabrikam = {
      seeds = [{ kind = "domain", name = "fabrikam.com" }]
    }
  }
}

run "applies_both_groups_through_the_real_script" {
  command = apply

  assert {
    condition     = length(terraform_data.discovery_group) == 2
    error_message = "Each discovery group gets its own terraform_data, and both provisioners succeeded."
  }

  assert {
    condition     = output.data_plane_endpoint == "https://westeurope.easm.defender.microsoft.com/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-euw-tst-001/workspaces/easm-ldo-euw-tst-001"
    error_message = "The data plane endpoint ARM reports is output and handed to the script."
  }
}

run "a_changed_group_is_sent_again" {
  command = apply

  variables {
    discovery_groups = {
      contoso = {
        description = "Contoso estate"
        seeds       = [{ kind = "domain", name = "contoso.com" }, { kind = "host", name = "www.contoso.com" }, { kind = "domain", name = "contoso.co.uk" }]
        excludes    = [{ kind = "host", name = "test.contoso.com" }]
        names       = ["Contoso"]
        run         = true
      }
      fabrikam = {
        seeds = [{ kind = "domain", name = "fabrikam.com" }]
      }
    }
  }

  assert {
    condition     = length(terraform_data.discovery_group["contoso"].triggers_replace.group.seeds) == 3
    error_message = "The added seed replaced the contoso instance, which reran the script with the new body."
  }
}
