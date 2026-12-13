output "registered_providers" {
  description = "The namespaces this module registers."
  value       = sort(keys(azurerm_resource_provider_registration.this))
}
