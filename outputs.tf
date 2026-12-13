output "data_plane_endpoint" {
  description = "The workspace's data plane URL as ARM reports it (properties.dataPlaneEndpoint). Discovery groups, seeds and inventory live behind it."
  value       = local.data_plane_endpoint
}

output "discovery_groups" {
  description = "Map of discovery group name to the body sent to the data plane (description, seeds, excludes, names, frequencyMilliseconds, and tier or templateId when set) and whether a run was requested."
  value       = { for name, g in local.discovery_groups : name => { body = g.body, run = g.run } }
}

output "label_ids" {
  description = "Map of label name to its resource id."
  value       = { for name, l in azapi_resource.label : name => l.id }
}

output "location" {
  description = "The workspace's region, normalised (for example westeurope)."
  value       = local.location
}

output "resource_provider_registration_state" {
  description = "The Microsoft.Easm registration state read at plan when resource_provider_registration is check, the state the register call returned when it is register, and null when it is skip."
  value = (
    var.resource_provider_registration == "check" ? local.resource_provider_state :
    var.resource_provider_registration == "register" ? one(azapi_resource_action.register_resource_provider[*].output.registration_state) :
    null
  )
}

output "tags" {
  description = "The tags applied to the workspace."
  value       = azapi_resource.this.tags
}

output "workspace_id" {
  description = "Resource id of the Defender EASM workspace."
  value       = azapi_resource.this.id
}

output "workspace_name" {
  description = "Name of the Defender EASM workspace."
  value       = azapi_resource.this.name
}
