# Minimal call: the workspace alone, in its own resource group. No labels and no discovery groups,
# so nothing is written to the data plane and no discovery run adds billable assets.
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
}
