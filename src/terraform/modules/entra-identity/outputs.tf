output "deployment_client_id" {
  description = "Application (client) ID of the deployment service principal (not a secret; the pipeline's ARM_CLIENT_ID)."
  value       = azuread_application.deployment.client_id
}

output "deployment_spn_object_id" {
  description = "Object ID of the deployment service principal: the value of deployment_spn_object_id of the identity module."
  value       = azuread_service_principal.deployment.object_id
}

output "security_group_object_ids" {
  description = "Object IDs of the security groups, keyed by name."
  value       = { for k, g in azuread_group.security : k => g.object_id }
}
