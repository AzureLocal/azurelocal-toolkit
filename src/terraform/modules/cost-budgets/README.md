# cost-budgets

Cost Management budgets on a subscription or a resource group, with actual and forecast e-mail alerts.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 01 landing zones, task 04 (cost budgets). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-01-landing-zones/full-deployment/task-04-create-cost-budgets`.

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `budgets` | `list(...)` | yes | Cost Management budgets (landing_zone.budgets[]). scope is subscription or resource_group; subscription_id is the subscription the budget sits on (the module builds the scope from it); resource_group_name is required when scope is resource_group. start_date is the first day of a month (YYYY-MM-DD). Thresholds are percentages (1 to 1000); a budget has at most five notifications in all. |

## Outputs

| Name | Description |
|---|---|
| `budget_ids` | Resource IDs of the budgets, keyed by scope and name. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "cost_budgets" {
  source = "../../modules/cost-budgets"

  budgets = [{
    name                = "budget-example-monthly"
    scope               = "subscription"
    subscription_id     = "00000000-0000-0000-0000-000000000000"
    amount              = 1000
    time_grain          = "Monthly"
    start_date          = "2027-01-01"
    thresholds          = [80, 100]
    forecast_thresholds = [100]
    contact_emails      = ["finops@example.com"]
  }]
}
```

## Notes

A budget only sends e-mails. Azure cannot change the time grain of an existing budget.
