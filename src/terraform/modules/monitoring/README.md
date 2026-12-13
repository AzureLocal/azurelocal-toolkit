# monitoring

Log Analytics workspace and an action group with an e-mail receiver for each address.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 04 task 09 (Log Analytics). PowerShell equivalent: `scripts/deploy/05-operational-foundations/phase-02-monitoring-observability` (`task-01-configure-log-analytics-workspace`, `task-04-setup-alerting`).

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `workspace_name` | `string` | yes | Name of the Log Analytics workspace. |
| `location` | `string` | yes | Azure region. |
| `resource_group_name` | `string` | yes | Resource group for monitoring resources. |
| `action_group_name` | `string` | yes | Name of the Azure Monitor action group (operations.monitoring.action_group). |
| `sku` | `string` | no | Log Analytics workspace SKU. PerGB2018 is the pay-as-you-go pricing tier Microsoft names for a new workspace (Microsoft Learn: Azure Monitor Logs pricing details); not a choice of a deployment. |
| `retention_days` | `number` | no | Log retention period in days (operations.monitoring.retention_days). Null leaves the Azure default, which is the registry default of the key. |
| `alert_email_addresses` | `list(string)` | no | Email addresses that receive the notifications of the action group. |
| `email_receiver_name_prefix` | `string` | no | Prefix of the name of each email receiver of the action group; the position of the address in alert_email_addresses follows it. |
| `tags` | `map(string)` | no | Tags to apply to all monitoring resources. |

## Outputs

| Name | Description |
|---|---|
| `workspace_id` | Log Analytics workspace resource ID. |
| `workspace_name` | Log Analytics workspace name. |
| `workspace_customer_id` | Log Analytics workspace customer (workspace) ID. |
| `workspace_primary_key` | Log Analytics workspace primary shared key. |
| `action_group_id` | Critical action group resource ID. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "monitoring" {
  source = "../../modules/monitoring"

  workspace_name        = "log-example-001"
  location              = "eastus"
  resource_group_name   = "rg-monitoring-001"
  action_group_name     = "ag-example-critical"
  alert_email_addresses = ["ops@example.com"]
}
```

## Notes

No alert rule, data collection endpoint or rule, Azure Monitor Agent extension or Azure Local Insights association is created here; see the gaps in [docs/terraform.md](../../../../docs/terraform.md).
