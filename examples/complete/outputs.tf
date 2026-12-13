output "data_plane_endpoint" {
  description = "The workspace's data plane URL."
  value       = module.defender_easm.data_plane_endpoint
}

output "discovery_groups" {
  description = "The discovery groups sent to the data plane."
  value       = module.defender_easm.discovery_groups
}

output "label_ids" {
  description = "Resource ids of the workspace labels."
  value       = module.defender_easm.label_ids
}

output "workspace_id" {
  description = "Resource id of the Defender EASM workspace."
  value       = module.defender_easm.workspace_id
}
