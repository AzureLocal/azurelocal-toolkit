# identity

Platform Key Vault (and an optional Azure Local cluster Key Vault) with diagnostics, role assignments of the deployment identity, and user-assigned managed identities.

## Guide task covered

- Implementation guide: 02-azure-foundation: phase 03 task 02 (role assignments), phase 04 task 10 (Key Vault). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-03-rbac-permissions` and `.../task-10-key-vault`.

## Providers

azurerm `~> 4.0` and azuread `~> 3.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `key_vault_name` | `string` | yes | Name of the platform Key Vault. |
| `location` | `string` | yes | Azure region. |
| `resource_group_name` | `string` | yes | Resource group for the Key Vault. |
| `key_vault_allowed_ips` | `list(string)` | no | IP ranges allowed to reach the platform Key Vault (key_vaults[purpose=management].allowed_ip_ranges). Empty keeps the Azure default (all networks). |
| `key_vault_soft_delete_retention_days` | `number` | yes | Days a deleted secret or the platform Key Vault stays recoverable, 7 to 90 (key_vaults[purpose=management].soft_delete_retention_days). |
| `key_vault_network_bypass` | `string` | no | Traffic that passes the network rules of the platform Key Vault: AzureServices (trusted Microsoft services) or None. |
| `enable_rbac_authorization` | `bool` | no | Both vaults authorize data access with Azure RBAC, not access policies (the role assignments of this module and of the deployment need it). |
| `log_analytics_workspace_id` | `string` | no | Log Analytics workspace ID for Key Vault diagnostics. Null: no diagnostic setting. |
| `diagnostics_enabled` | `bool` | no | Send the platform Key Vault's logs and metrics to log_analytics_workspace_id. The environment always creates the workspace. |
| `diagnostic_setting_name_prefix` | `string` | no | Prefix of the name of the diagnostic setting of the platform Key Vault; the vault name follows it. |
| `diagnostic_log_categories` | `list(string)` | no | Log categories of the platform Key Vault sent to the workspace. |
| `diagnostic_metric_categories` | `list(string)` | no | Metric categories of the platform Key Vault sent to the workspace. |
| `azl_key_vault_name` | `string` | no | Name of the Azure Local cluster Key Vault (optional). |
| `azl_key_vault_resource_group` | `string` | no | Resource group for the Azure Local Key Vault. |
| `deployment_spn_object_id` | `string` | yes | Object ID of the deployment service principal (sp-azurelocal-deploy). |
| `azure_local_subscription_id` | `string` | yes | Subscription ID for the Azure Local resources. |
| `spn_subscription_roles` | `list(string)` | no | Subscription-level RBAC roles for the deployment SPN. |
| `spn_resource_group_roles` | `list(...)` | no | Resource-group-level roles of the deployment SPN (azure.automation_identity.resource_group_roles[]): a resource group of the Azure Local subscription and its roles. |
| `managed_identities` | `map(object({ name = string resource_group = string }))` | no | Map of managed identity configurations to create. |
| `tags` | `map(string)` | no | Tags to apply to all identity resources. |
| `environment_class` | `string` | yes | scenario.environment_class: lab, test, dev, production or dmz. Purge protection of the platform vault is on except in lab, test and dev (the rule of Deploy-KeyVaults.ps1). The cluster vault has none, as Microsoft's deployment template creates it. |
| `azl_key_vault_soft_delete_retention_days` | `number` | yes | cluster.key_vault.soft_delete_retention_days: days a deleted secret or the cluster Key Vault stays recoverable, 7 to 90 (ARM softDeleteRetentionDays). |

## Outputs

| Name | Description |
|---|---|
| `key_vault_id` | Platform Key Vault resource ID. |
| `key_vault_uri` | Platform Key Vault URI. |
| `key_vault_name` | Platform Key Vault name. |
| `azl_key_vault_id` | Azure Local Key Vault resource ID. |
| `managed_identity_ids` | Map of managed identity key to principal ID. |
| `managed_identity_client_ids` | Map of managed identity key to client ID. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "identity" {
  source = "../../modules/identity"

  key_vault_name                           = "kv-example-001"
  location                                 = "eastus"
  resource_group_name                      = "rg-identity-001"
  key_vault_soft_delete_retention_days     = 90
  azl_key_vault_soft_delete_retention_days = 90
  environment_class                        = "production"
  deployment_spn_object_id                 = "00000000-0000-0000-0000-000000000000"
  azure_local_subscription_id              = "00000000-0000-0000-0000-000000000000"
  spn_subscription_roles                   = ["Contributor"]
}
```

## Notes

The Key Vault uses RBAC authorization. The module never creates a client secret.
