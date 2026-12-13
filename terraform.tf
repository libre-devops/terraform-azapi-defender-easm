terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    # 2.6.1 fixes a regression in 2.6.0 where the default retry policy did nothing, and the workspace
    # leans on retries while a resource provider registration settles.
    azapi = {
      source  = "Azure/azapi"
      version = ">= 2.6.1, < 3.0.0"
    }
  }
}
