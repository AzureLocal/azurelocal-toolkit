# =============================================================================
# resource-providers - registers the resource providers Azure Local needs
# (task: 02-azure-foundation phase 02, Register-ResourceProviders.ps1).
#
# Built from Microsoft's standard:
#   Microsoft Learn: Assign required permissions for Azure Local deployment (Azure prerequisites: register the required resource providers)
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-arc-register-server-permissions
# Azure Verified Modules (AVM): none. The AVM Terraform resource index has no module for resource provider registration, so the module uses
# azurerm_resource_provider_registration. Recheck each release.
# =============================================================================
# The root's azurerm provider must set resource_provider_registrations = "none"
# (or "core"), so the provider does not register the same namespaces itself.
# A registration is never removed on destroy that way: this module only
# registers, like the script (it never unregisters a provider).
# =============================================================================

resource "azurerm_resource_provider_registration" "this" {
  for_each = var.resource_providers

  name = each.value

  dynamic "feature" {
    for_each = lookup(var.provider_features, each.value, [])

    content {
      name       = feature.value
      registered = true
    }
  }
}
