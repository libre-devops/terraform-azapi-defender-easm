<!--
  Header for the minimal example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>


# Minimal example

The Defender EASM workspace alone, in its own resource group in North Europe (Defender EASM is not
offered in UK South). No labels and no discovery groups, so nothing is written to the data plane and
no discovery adds billable assets.

Applying it creates a real workspace, which starts the 30 day trial and bills after it.
`just e2e minimal` applies then always destroys, and needs `EASM_ACCEPT_BILLING=yes`.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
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
```

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9.0, < 2.0.0 |
| <a name="requirement_azapi"></a> [azapi](#requirement\_azapi) | >= 2.6.1, < 3.0.0 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | >= 5.0.0, < 6.0.0 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_defender_easm"></a> [defender\_easm](#module\_defender\_easm) | ../../ | n/a |
| <a name="module_rg"></a> [rg](#module\_rg) | libre-devops/rg/azurerm | ~> 5.0 |
| <a name="module_tags"></a> [tags](#module\_tags) | libre-devops/tags/azurerm | ~> 4.0 |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_deployed_branch"></a> [deployed\_branch](#input\_deployed\_branch) | Git branch the deployment came from, for the DeployedBranch tag. | `string` | `""` | no |
| <a name="input_deployed_repo"></a> [deployed\_repo](#input\_deployed\_repo) | Repository URL the deployment came from, for the DeployedRepo tag. | `string` | `""` | no |
| <a name="input_loc"></a> [loc](#input\_loc) | Outfix: short Azure region code used in resource names. Defender EASM is not offered in UK South, so the default is North Europe. | `string` | `"eun"` | no |
| <a name="input_managed_identity_client_id"></a> [managed\_identity\_client\_id](#input\_managed\_identity\_client\_id) | Client id of the user-assigned managed identity Terraform and the discovery group script sign in as. Null for a system-assigned identity. | `string` | `null` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Map of short region codes to Azure region slugs, limited to regions Defender EASM runs in. | `map(string)` | <pre>{<br/>  "eun": "northeurope",<br/>  "eus": "eastus",<br/>  "euw": "westeurope",<br/>  "frc": "francecentral",<br/>  "sdc": "swedencentral"<br/>}</pre> | no |
| <a name="input_short"></a> [short](#input\_short) | Infix: short product code used in resource names. | `string` | `"ldo"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_data_plane_endpoint"></a> [data\_plane\_endpoint](#output\_data\_plane\_endpoint) | The workspace's data plane URL. |
| <a name="output_workspace_id"></a> [workspace\_id](#output\_workspace\_id) | Resource id of the Defender EASM workspace. |
<!-- END_TF_DOCS -->
