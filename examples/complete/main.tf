# Complete call: the workspace, two labels and a discovery group built from the seeds variable.
# The discovery group is written to the data plane by the module's script, signed in as the managed
# identity. No discovery run is started unless run_discovery is true: discovery fills the inventory,
# and the inventory is what Defender EASM bills for once the free trial ends.
locals {
  location  = lookup(var.regions, var.loc, "westeurope")
  rg_name   = "rg-${var.short}-${var.loc}-${terraform.workspace}-001"
  easm_name = "easm-${var.short}-${var.loc}-${terraform.workspace}-001"
}

module "tags" {
  source  = "libre-devops/tags/azurerm"
  version = "~> 4.0"

  cost_centre     = "1888/67"
  owner           = "soc@example.com"
  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo
}

module "rg" {
  source  = "libre-devops/rg/azurerm"
  version = "~> 5.0"

  resource_groups = [{ name = local.rg_name, location = local.location, tags = module.tags.tags }]
}

module "defender_easm" {
  source = "../../"

  name              = local.easm_name
  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  # The same identity the providers use. It needs Contributor on the workspace for the data plane,
  # which it already has when it is Contributor on the resource group.
  managed_identity_client_id = var.managed_identity_client_id

  labels = {
    approved    = { display_name = "Approved", color = "green" }
    third-party = { display_name = "Third party", color = "blue" }
  }

  discovery_groups = {
    (var.discovery_group_name) = {
      description = "Built from the seeds variable by Terraform."
      seeds       = var.seeds
      excludes    = var.excludes
      run         = var.run_discovery
    }
  }
}
