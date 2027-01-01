# =============================================================================
# Providers for the Azure Local cluster root module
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
#
# The cluster module requires azuread ~> 2.50.0. This root is separate because
# the rest of the repository uses azuread ~> 3.0.
# =============================================================================

terraform {
  required_version = ">= 1.16.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
    modtm = {
      source  = "Azure/modtm"
      version = "~> 0.3"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 2.50.0"
    }
  }
}

provider "azurerm" {
  # The checks before the apply require the resource providers Azure Local needs. By default the provider registers a long
  # list of others in the subscription, and the plan fails when one of them cannot be registered.
  resource_provider_registrations = "none"

  features {
    storage {
      # The witness account is created and read through Azure Resource Manager only, as the ARM template does;
      # the runner then needs no route to the account's blob and queue addresses.
      data_plane_available = false
    }
  }

  use_oidc        = true
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id
}

provider "azapi" {
  use_oidc        = true
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id
}

provider "azuread" {
  use_oidc  = true
  tenant_id = var.tenant_id
}
