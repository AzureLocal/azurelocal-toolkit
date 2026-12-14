# =============================================================================
# Azure Local Environment — Providers
# =============================================================================

terraform {
  # Same constraints in every unit (see README.md, Version constraints). Terraform 1.16 is the floor of the AVM virtual machine 0.22.1 and Log Analytics workspace 0.7.0 modules.
  required_version = ">= 1.16.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = var.purge_soft_delete_on_destroy
    }
    resource_group {
      prevent_deletion_if_contains_resources = var.prevent_deletion_if_contains_resources
    }
  }


  # Sign-in is by OpenID Connect (workload identity federation) or the Azure CLI session: no client secret, ever.
  use_oidc = true

  subscription_id = var.azure_local_subscription_id
}

provider "azuread" {
  # OpenID Connect or the Azure CLI session: no client secret.
  use_oidc = true
}

# The Azure Verified Modules (resource groups, role assignments, identities, networking, Log Analytics, virtual machines) use AzAPI.
provider "azapi" {
  # OpenID Connect or the Azure CLI session: no client secret.
  use_oidc = true

  subscription_id = var.azure_local_subscription_id
}
