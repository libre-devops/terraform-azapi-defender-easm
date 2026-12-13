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

variable "short" {
  description = "Infix: short product code used in resource names."
  type        = string
  default     = "ldo"
}
