output "budget_ids" {
  description = "Resource IDs of the budgets, keyed by scope and name."
  value = merge(
    { for k, v in azurerm_consumption_budget_subscription.this : k => v.id },
    { for k, v in azurerm_consumption_budget_resource_group.this : k => v.id },
  )
}
