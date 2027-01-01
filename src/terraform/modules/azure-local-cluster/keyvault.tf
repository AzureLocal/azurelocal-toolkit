# =============================================================================
# azure-local-cluster - the witness storage account, the Key Vault and its secrets
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

resource "azurerm_storage_account" "witness" {
  name                             = var.witness_storage_account_name
  resource_group_name              = local.resource_group_name
  location                         = var.location
  account_tier                     = split("_", var.storage_account_type)[0]
  account_replication_type         = split("_", var.storage_account_type)[1]
  min_tls_version                  = "TLS1_2"
  allow_nested_items_to_be_public  = false
  cross_tenant_replication_enabled = false
  tags                             = var.tags
}

resource "azurerm_key_vault" "deployment" {
  count = var.create_key_vault ? 1 : 0

  name                            = var.keyvault_name
  resource_group_name             = local.resource_group_name
  location                        = var.location
  tenant_id                       = var.tenant_id
  sku_name                        = "standard"
  enable_rbac_authorization       = true
  enabled_for_deployment          = true
  enabled_for_disk_encryption     = true
  enabled_for_template_deployment = true
  public_network_access_enabled   = true
  # The template sets no purge protection. It can't be turned off again, and it keeps the name of a deleted vault for the
  # whole retention time.
  purge_protection_enabled   = false
  soft_delete_retention_days = var.keyvault_soft_delete_retention_days
  tags                       = var.tags
}

data "azurerm_key_vault" "existing" {
  count = var.create_key_vault ? 0 : 1

  name                = var.keyvault_name
  resource_group_name = local.resource_group_name
}

locals {
  secret_names = ["AzureStackLCMUserCredential", "LocalAdminCredential", "WitnessStorageKey"]
  secret_values = {
    AzureStackLCMUserCredential = "${var.deployment_user}:${var.deployment_user_password}"
    LocalAdminCredential        = "${var.local_admin_user}:${var.local_admin_password}"
    WitnessStorageKey           = azurerm_storage_account.witness.primary_access_key
  }
}

# The secrets are written through Azure Resource Manager, as the template writes them. The released module writes them
# through the vault's data plane, which needs Key Vault Secrets Officer on a vault that this apply has only just created;
# this way the roles that create the vault are enough. A PUT also adds a version to a secret that exists.
resource "azapi_resource_action" "key_vault_secret" {
  for_each = toset(local.secret_names)

  type        = "Microsoft.KeyVault/vaults/secrets@2023-07-01"
  resource_id = "${local.key_vault.id}/secrets/${var.name}-${each.key}"
  method      = "PUT"
  body = {
    properties = {
      contentType = "Secret"
      value       = base64encode(local.secret_values[each.key])
      attributes = {
        enabled = true
      }
    }
  }
}
