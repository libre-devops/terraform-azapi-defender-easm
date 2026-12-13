<!--
  Header for the complete example README. Edit this file, then run `just docs`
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


# Complete example

The workspace, two labels, and a discovery group built from the `seeds` variable. The providers and
the discovery group script all sign in as the managed identity, set with `managed_identity_client_id`
for a user-assigned one.

Seeds are assets you already know are yours (domains, hosts, IP blocks and so on), which discovery
starts from and works outwards from. The module README's "Seeds and discovery groups" section
explains each kind. The default seeds here are documentation values (`example.com` from RFC 2606,
`192.0.2.0/24` from RFC 5737): replace them with your own estate.

Terraform starts a discovery run only when `run_discovery = true`, because discovery fills the
inventory Defender EASM bills for once the trial ends. The group also has a weekly rerun schedule,
and Microsoft does not say whether a group that has never been run starts on it by itself, so check
the run history in the portal after applying.

Applying it creates a real workspace. `just e2e complete` applies then always destroys, and needs
`EASM_ACCEPT_BILLING=yes`.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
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
| <a name="input_discovery_group_name"></a> [discovery\_group\_name](#input\_discovery\_group\_name) | Name of the discovery group built from seeds. | `string` | `"example-estate"` | no |
| <a name="input_excludes"></a> [excludes](#input\_excludes) | Assets discovery must leave out, as { kind, name } pairs: for example a host on your domain that a third party runs. Excluded assets are neither used as seeds nor added to the inventory. | <pre>list(object({<br/>    kind = string<br/>    name = string<br/>  }))</pre> | `[]` | no |
| <a name="input_loc"></a> [loc](#input\_loc) | Outfix: short Azure region code used in resource names. Defender EASM is not offered in UK South, so the default is North Europe. | `string` | `"eun"` | no |
| <a name="input_managed_identity_client_id"></a> [managed\_identity\_client\_id](#input\_managed\_identity\_client\_id) | Client id of the user-assigned managed identity Terraform and the discovery group script sign in as. Null for a system-assigned identity. | `string` | `null` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Map of short region codes to Azure region slugs, limited to regions Defender EASM runs in. | `map(string)` | <pre>{<br/>  "eun": "northeurope",<br/>  "eus": "eastus",<br/>  "euw": "westeurope",<br/>  "frc": "francecentral",<br/>  "sdc": "swedencentral"<br/>}</pre> | no |
| <a name="input_run_discovery"></a> [run\_discovery](#input\_run\_discovery) | Start a discovery run as soon as the group is created or changed. Off by default: discovery fills the inventory EASM bills for after the free trial. | `bool` | `false` | no |
| <a name="input_seeds"></a> [seeds](#input\_seeds) | Assets you already know are yours, which discovery starts from, as { kind, name } pairs: domain, host, ipBlock, as, contact or attribute (see the module README's "Seeds and discovery groups" section). The defaults are documentation values (RFC 2606 and RFC 5737): replace them with your own estate. | <pre>list(object({<br/>    kind = string<br/>    name = string<br/>  }))</pre> | <pre>[<br/>  {<br/>    "kind": "domain",<br/>    "name": "example.com"<br/>  },<br/>  {<br/>    "kind": "host",<br/>    "name": "www.example.com"<br/>  },<br/>  {<br/>    "kind": "ipBlock",<br/>    "name": "192.0.2.0/24"<br/>  }<br/>]</pre> | no |
| <a name="input_short"></a> [short](#input\_short) | Infix: short product code used in resource names. | `string` | `"ldo"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_data_plane_endpoint"></a> [data\_plane\_endpoint](#output\_data\_plane\_endpoint) | The workspace's data plane URL. |
| <a name="output_discovery_groups"></a> [discovery\_groups](#output\_discovery\_groups) | The discovery groups sent to the data plane. |
| <a name="output_label_ids"></a> [label\_ids](#output\_label\_ids) | Resource ids of the workspace labels. |
| <a name="output_workspace_id"></a> [workspace\_id](#output\_workspace\_id) | Resource id of the Defender EASM workspace. |
<!-- END_TF_DOCS -->
