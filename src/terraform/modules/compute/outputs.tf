# =============================================================================
# Compute Module — Outputs
# =============================================================================

output "vm_ids" {
  description = "Map of VM key to VM resource ID."
  value       = { for k, vm in module.vm : k => vm.resource_id }
}

output "vm_private_ips" {
  description = "Map of VM key to private IP address (the address landing_zone.virtual_machines[].private_ip sets, static)."
  value       = { for k, v in var.management_vms : k => v.private_ip }
}

output "vm_identity_principal_ids" {
  description = "Map of VM key to system-assigned managed identity principal ID."
  value       = { for k, vm in module.vm : k => vm.system_assigned_mi_principal_id }
}
