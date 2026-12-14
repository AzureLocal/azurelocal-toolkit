# =============================================================================
# Monitoring Module — Outputs
# =============================================================================

output "workspace_id" {
  description = "Log Analytics workspace resource ID."
  value       = module.log_analytics.resource_id
}

output "workspace_name" {
  description = "Log Analytics workspace name."
  value       = module.log_analytics.name
}

output "workspace_customer_id" {
  description = "Log Analytics workspace customer (workspace) ID."
  value       = module.log_analytics.resource.workspace_id
}

output "workspace_primary_key" {
  description = "Log Analytics workspace primary shared key."
  value       = module.log_analytics.resource.primary_shared_key
  sensitive   = true
}

output "action_group_id" {
  description = "Critical action group resource ID."
  value       = module.action_group.resource_id
}
