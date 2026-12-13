variable "resource_providers" {
  type        = set(string)
  description = "Resource provider namespaces to register in the subscription of the azurerm provider. The toolkit's one list is Get-AzlArmMandatoryProvider (13 providers), plus Get-AzlSimplifiedProvisioningProvider when scenario.os_install is simplified."
}

variable "provider_features" {
  type        = map(set(string))
  description = "Preview features to register with a provider: provider namespace to the set of feature names (for example Microsoft.DeviceOnboarding to AzureLocalZTP). A namespace here must also be in resource_providers."

  validation {
    condition     = alltrue([for ns, _ in var.provider_features : contains(var.resource_providers, ns)])
    error_message = "Every namespace in provider_features must also be listed in resource_providers."
  }
}
