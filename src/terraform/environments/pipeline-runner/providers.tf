# Sign in locally with az login. In GitHub Actions, use OIDC with ARM_USE_OIDC=true.
# On the runner VM, use ARM_USE_MSI=true and set ARM_CLIENT_ID to the UAMI client ID.
# The VM bootstrap uses that same UAMI to read its registration credential.
provider "azurerm" {
  features {}

  use_oidc        = true
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id
}
