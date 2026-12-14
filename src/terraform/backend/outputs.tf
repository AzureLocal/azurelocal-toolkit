# =============================================================================
# Backend Bootstrap Outputs
# =============================================================================

output "resource_group_name" {
  description = "Name of the resource group containing the state storage."
  value       = module.resource_group.name
}

output "storage_account_name" {
  description = "Name of the storage account for Terraform state."
  value       = module.storage_account.name
}

output "container_name" {
  description = "Name of the blob container for state files."
  value       = var.container_name
}

output "backend_config" {
  description = "Backend settings for terraform init -backend-config. New-IacVariableFiles.ps1 writes the same values to backend.hcl from devops.state."
  value       = <<-EOT
    resource_group_name  = "${module.resource_group.name}"
    storage_account_name = "${module.storage_account.name}"
    container_name       = "${var.container_name}"
    use_azuread_auth     = true
  EOT
}
