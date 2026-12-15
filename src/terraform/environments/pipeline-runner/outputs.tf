output "uami_client_id" {
  description = "Client ID to use with ARM_CLIENT_ID on the runner VM."
  value       = module.identity.client_id
}

output "uami_principal_id" {
  description = "UAMI principal ID for auditing role assignments."
  value       = module.identity.principal_id
}

output "uami_resource_id" {
  description = "ARM resource ID of the UAMI."
  value       = module.identity.resource_id
}

output "vm_name" {
  description = "Runner VM name."
  value       = module.virtual_machine.name
}

output "vm_private_ip" {
  description = "Private IP of the runner VM NIC."
  value       = data.azurerm_network_interface.runner.private_ip_address
}

output "federated_subjects" {
  description = "Environment-scoped GitHub OIDC subjects trusted by the UAMI."
  value       = local.federated_subjects
}

output "role_assignment_scopes" {
  description = "Scopes assigned to the UAMI, including the registration Key Vault."
  value       = [for assignment in values(local.role_assignment_requests) : assignment.scope]
}
