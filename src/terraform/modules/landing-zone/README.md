# landing-zone

Management groups, subscription placement and resource groups.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 01 landing zones: task 01 (management groups), task 03 (resource groups); subscription placement of task 02. PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-01-landing-zones`.

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `management_groups` | `list(...)` | no | The management groups to create (landing_zone.management_groups[]): name, display name (empty uses the name) and the name of the parent group (empty: the tenant root group). |
| `subscriptions` | `list(...)` | no | The subscriptions to place (landing_zone.subscriptions[]): name, id and the name of the management group the subscription goes under. One with no id or no management group is left where it is. |
| `resource_groups` | `map(string)` | no | Map of resource group key to name. All created in var.location. |
| `location` | `string` | yes | Azure region for all resource groups. |
| `tags` | `map(string)` | no | Tags to apply to all resource groups. |

## Outputs

| Name | Description |
|---|---|
| `management_group_ids` | Map of management group name to ID. |
| `resource_group_ids` | Map of resource group key to resource group ID. |
| `resource_group_names` | Map of resource group key to resource group name. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "landing_zone" {
  source = "../../modules/landing-zone"

  management_groups = [
    { name = "mg-contoso", display_name = "Contoso", parent = "" },
    { name = "mg-contoso-platform", display_name = "Platform", parent = "mg-contoso" },
  ]
  subscriptions = [
    { name = "sub-connectivity", id = "00000000-0000-0000-0000-000000000000", management_group = "mg-contoso-platform" },
  ]
  resource_groups = { hub = "rg-hub-001" }
  location        = "eastus"
  tags            = { environment = "example" }
}
```

## Notes

The tree is built level by level from `parent` (at most six levels). The state addresses are keyed by name: see the state move section of the [Terraform README](../../README.md).
