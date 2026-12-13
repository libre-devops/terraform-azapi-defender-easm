# Forwarded into the tags module for the DeployedBranch / DeployedRepo tags. Empty when run locally.
variable "deployed_branch" {
  description = "Git branch the deployment came from, for the DeployedBranch tag."
  type        = string
  default     = ""
}

variable "deployed_repo" {
  description = "Repository URL the deployment came from, for the DeployedRepo tag."
  type        = string
  default     = ""
}

variable "discovery_group_name" {
  description = "Name of the discovery group built from seeds."
  type        = string
  default     = "example-estate"
}

variable "excludes" {
  description = "Assets discovery must leave out, as { kind, name } pairs: for example a host on your domain that a third party runs. Excluded assets are neither used as seeds nor added to the inventory."
  type = list(object({
    kind = string
    name = string
  }))
  default = []
}

variable "loc" {
  description = "Outfix: short Azure region code used in resource names. Defender EASM is not offered in UK South, so the default is North Europe."
  type        = string
  default     = "eun"
}

variable "managed_identity_client_id" {
  description = "Client id of the user-assigned managed identity Terraform and the discovery group script sign in as. Null for a system-assigned identity."
  type        = string
  default     = null
}

variable "regions" {
  description = "Map of short region codes to Azure region slugs, limited to regions Defender EASM runs in."
  type        = map(string)
  default = {
    euw = "westeurope"
    eun = "northeurope"
    frc = "francecentral"
    sdc = "swedencentral"
    eus = "eastus"
  }
}

variable "run_discovery" {
  description = "Start a discovery run as soon as the group is created or changed. Off by default: discovery fills the inventory EASM bills for after the free trial."
  type        = bool
  default     = false
}

variable "seeds" {
  description = "Assets you already know are yours, which discovery starts from, as { kind, name } pairs: domain, host, ipBlock, as, contact or attribute (see the module README's \"Seeds and discovery groups\" section). The defaults are documentation values (RFC 2606 and RFC 5737): replace them with your own estate."
  type = list(object({
    kind = string
    name = string
  }))
  default = [
    { kind = "domain", name = "example.com" },
    { kind = "host", name = "www.example.com" },
    { kind = "ipBlock", name = "192.0.2.0/24" },
  ]
}

variable "short" {
  description = "Infix: short product code used in resource names."
  type        = string
  default     = "ldo"
}
