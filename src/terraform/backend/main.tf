# =============================================================================
# Terraform Backend Bootstrap
# =============================================================================
# Purpose: Provisions the Azure Storage Account used for Terraform remote state.
# Run this ONCE before any other Terraform operations.
#
# Built from Microsoft's standard and Azure Verified Modules (AVM):
#   Microsoft Learn: Store Terraform state in Azure Storage
#     https://learn.microsoft.com/azure/developer/terraform/store-state-in-azure-storage
#   Resource group:  Azure/avm-res-resources-resourcegroup/azurerm 0.5.0 (Available)
#     https://registry.terraform.io/modules/Azure/avm-res-resources-resourcegroup/azurerm/0.5.0
#   Storage account, blob container and network rules: Azure/avm-res-storage-storageaccount/azurerm 0.11.0 (Available)
#     https://registry.terraform.io/modules/Azure/avm-res-storage-storageaccount/azurerm/0.11.0
# Each module is pinned to an exact version (a module below 1.0.0 may change in a minor release, AVM SNFR17), with enable_telemetry = false.
# Both modules use the AzAPI provider. Sign-in is by OpenID Connect or the Azure CLI session: no client secret, no storage key.
#
# Every value comes from devops.state, azure and tags of infrastructure.yml
# (terraform/backend/terraform.tfvars.json, written by New-IacVariableFiles.ps1):
#   terraform init
#   terraform plan -var-file=terraform.tfvars.json -out=tfplan
#   terraform apply tfplan
#
# A bootstrap that an earlier version of this folder created (azurerm_resource_group, azurerm_storage_account, azurerm_storage_container and
# azurerm_storage_account_network_rules in its local state) is not moved to the modules by Terraform: the resource types differ (azurerm to
# azapi). Do not apply over it; see the Terraform README (Moving an existing backend bootstrap).
# =============================================================================

terraform {
  # Same constraints in every unit (see ../README.md, Version constraints).
  required_version = ">= 1.16.0, < 2.0.0"

  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
  }
}

# The Azure Verified Modules below use AzAPI.
provider "azapi" {
  # Sign-in is by OpenID Connect (workload identity federation) or the Azure CLI session: no client secret, ever.
  use_oidc = true

  subscription_id = var.subscription_id
}

locals {
  # state_tags are settings of this code (class c in the registry); tags come from the tags section of the file.
  state_tags = merge(var.tags, var.state_tags)
}

# -----------------------------------------------------------------------------
# Resource Group for Terraform State
# -----------------------------------------------------------------------------
module "resource_group" {
  source  = "Azure/avm-res-resources-resourcegroup/azurerm"
  version = "0.5.0"

  name             = var.resource_group_name
  location         = var.location
  tags             = local.state_tags
  enable_telemetry = false
}

# -----------------------------------------------------------------------------
# Storage Account for Terraform State, with its blob container and network rules
# -----------------------------------------------------------------------------
# The module sets the access the state needs and nothing more: shared key access is off (the backend signs in by Entra ID), blob public
# access is off, HTTPS only. Everything not listed in the network rules is denied.
# -----------------------------------------------------------------------------
resource "terraform_data" "state_checks" {
  lifecycle {
    # IP rules apply to public network access only: with public access off they would be dead (Microsoft Learn: Configure Azure
    # Storage firewalls and virtual networks, https://learn.microsoft.com/azure/storage/common/storage-network-security).
    precondition {
      condition     = length(var.allowed_ip_ranges) == 0 || var.public_network_access_enabled
      error_message = "devops.state.allowed_ip_ranges needs devops.state.public_network_access = true: IP rules apply to public network access only."
    }
  }
}

module "storage_account" {
  source  = "Azure/avm-res-storage-storageaccount/azurerm"
  version = "0.11.0"

  name                          = var.storage_account_name
  location                      = module.resource_group.location
  parent_id                     = module.resource_group.resource_id
  account_tier                  = var.account_tier
  account_replication_type      = var.replication_type
  public_network_access_enabled = var.public_network_access_enabled
  # TLS 1.2 is the minimum version Azure Storage supports from 3 February 2026 (Microsoft Learn: Enforce a minimum required version of
  # Transport Layer Security (TLS) for requests to a storage account, https://learn.microsoft.com/azure/storage/common/transport-layer-security-configure-minimum-version).
  min_tls_version = "TLS1_2"

  blob_properties = {
    versioning_enabled = var.versioning_enabled

    delete_retention_policy = {
      enabled = true
      days    = var.blob_soft_delete_retention_days
    }

    container_delete_retention_policy = {
      enabled = true
      days    = var.container_soft_delete_retention_days
    }
  }

  containers = {
    tfstate = {
      name = var.container_name
      # The state holds names, IDs and generated passwords: the container is never readable without sign-in.
      public_access = "None"
    }
  }

  network_rules = {
    default_action = "Deny"
    bypass         = var.network_bypass
    ip_rules       = var.allowed_ip_ranges
  }

  tags             = local.state_tags
  enable_telemetry = false

  depends_on = [terraform_data.state_checks]
}
