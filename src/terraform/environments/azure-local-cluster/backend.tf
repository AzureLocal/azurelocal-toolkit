# =============================================================================
# Azure Local cluster Terraform state
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
# Azure Verified Modules (AVM):
#   Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2
#     https://registry.terraform.io/modules/Azure/avm-res-azurestackhci-cluster/azurerm/2.0.2
#     Status: Available; recheck each release.
#   Azure/avm-res-azurestackhci-logicalnetwork/azurerm 2.0.0
#     https://registry.terraform.io/modules/Azure/avm-res-azurestackhci-logicalnetwork/azurerm/2.0.0
#     Status: Available; recheck each release.
# =============================================================================

terraform {
  backend "azurerm" {
    # Supply state location settings through backend.hcl at init.
    use_azuread_auth = true
    use_oidc         = true
  }
}
