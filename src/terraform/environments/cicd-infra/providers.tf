# =============================================================================
# CI/CD infrastructure - providers
# =============================================================================
# Sign-in is by environment, never by variable:
#   workstation        az login                     (the provider uses the CLI session)
#   GitHub / GitLab    ARM_USE_OIDC=true plus ARM_CLIENT_ID, ARM_TENANT_ID (federated credential)
#   Azure DevOps       a service connection with workload identity federation
#   a runner VM        ARM_USE_MSI=true plus ARM_CLIENT_ID (the runner's managed identity)
# =============================================================================

terraform {
  # Same constraints in every unit (see README.md, Version constraints): Terraform 1.16 is the floor of the AVM virtual machine and Log Analytics modules; AVM modules use azapi ~> 2.12.
  required_version = ">= 1.16.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

# The subscription that holds the runners (the DevOps subscription).
provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = var.prevent_deletion_if_contains_resources
    }
  }

  use_oidc            = true # OpenID Connect or the Azure CLI session: no client secret.
  subscription_id     = var.subscription_id
  tenant_id           = var.tenant_id
  storage_use_azuread = var.storage_use_azuread
}

# The subscription that holds the hub VNet (the connectivity subscription). Only used for the hub half of the peering.
provider "azurerm" {
  alias = "hub"

  features {}

  use_oidc            = true
  subscription_id     = coalesce(var.hub_subscription_id, var.subscription_id)
  tenant_id           = var.tenant_id
  storage_use_azuread = var.storage_use_azuread
}
