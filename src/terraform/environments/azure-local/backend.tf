# =============================================================================
# Azure Local Environment — Backend Configuration
# =============================================================================
# The settings are not in this file. New-IacVariableFiles.ps1 writes them to
# terraform/azure-local/backend.hcl from devops.state of infrastructure.yml:
#   terraform init -backend-config=backend.hcl
# No key and no SAS token: sign-in is by Entra ID.
# =============================================================================

terraform {
  backend "azurerm" {
    # Entra ID sign-in only: OpenID Connect in a pipeline, the Azure CLI session on a workstation. No access key, no SAS token, no client secret.
    use_azuread_auth = true
    use_oidc         = true
  }
}
