output "data_plane_endpoint" {
  description = "The workspace's data plane URL."
  value       = module.defender_easm.data_plane_endpoint
}

output "workspace_id" {
  description = "Resource id of the Defender EASM workspace."
  value       = module.defender_easm.workspace_id
}
