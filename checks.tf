# check blocks run after every plan and apply and warn, without blocking, when an invariant does not
# hold. Hard failures are variable validations and the workspace's precondition instead.

# Catches a workspace ARM created but left in a failed or still running state, which would leave the
# discovery groups with no usable data plane behind it.
check "workspace_provisioned" {
  assert {
    condition     = lower(try(coalesce(azapi_resource.this.output.provisioning_state, "Succeeded"), "Succeeded")) == "succeeded"
    error_message = "Defender EASM workspace ${var.name} reports provisioningState ${try(azapi_resource.this.output.provisioning_state, "unknown")}; discovery groups need a workspace that finished provisioning."
  }
}

# The script builds <region>.easm.defender.microsoft.com itself when ARM reports no data plane
# endpoint. That is the documented form, but an empty endpoint is worth knowing about.
check "data_plane_endpoint_reported" {
  assert {
    condition     = length(var.discovery_groups) == 0 || local.data_plane_endpoint != ""
    error_message = "ARM reported no data plane endpoint for workspace ${var.name}, so the discovery group script fell back to https://${local.location}.easm.defender.microsoft.com (advisory)."
  }
}

# The data plane is regional: an endpoint in another region than the workspace means the module's
# assumptions about the service no longer hold.
check "data_plane_endpoint_in_workspace_region" {
  assert {
    condition     = local.data_plane_endpoint == "" || startswith(trimprefix(lower(local.data_plane_endpoint), "https://"), "${local.location}.")
    error_message = "Workspace ${var.name} is in ${local.location}, but ARM reports its data plane at ${local.data_plane_endpoint} (advisory)."
  }
}
