# =============================================================================
# resource-providers - registers the resource providers Azure Local needs
# (task: 02-azure-foundation phase 02, Register-ResourceProviders.ps1).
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
