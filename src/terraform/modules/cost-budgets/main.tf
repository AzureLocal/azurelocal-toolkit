# =============================================================================
# cost-budgets - Cost Management budgets (task: 02-azure-foundation phase 01
# task 04, Deploy-CostBudgets.ps1). A budget only sends e-mails: it never stops,
# limits or deletes anything. Azure cannot change the time grain of a budget.
#
# Built from Microsoft's standard:
#   Microsoft Learn: Tutorial: Create and manage budgets (Cost Management)
#     https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets
# Azure Verified Modules (AVM): the Terraform module Azure/avm-res-consumption-budget/azurerm is Proposed in the AVM index and has no
# registry release, so the budgets are azurerm_consumption_budget_* resources. Recheck each release: when the module is Available,
# replace them.
# =============================================================================

locals {
  subscription_budgets = { for b in var.budgets : "${b.subscription_id}/${b.name}" => b if b.scope == "subscription" }
  group_budgets        = { for b in var.budgets : "${b.subscription_id}/${b.resource_group_name}/${b.name}" => b if b.scope == "resource_group" }
}

resource "azurerm_consumption_budget_subscription" "this" {
  for_each = local.subscription_budgets

  name            = each.value.name
  subscription_id = "/subscriptions/${each.value.subscription_id}"
  amount          = each.value.amount
  time_grain      = each.value.time_grain

  time_period {
    start_date = "${each.value.start_date}T00:00:00Z"
    end_date   = each.value.end_date == null ? null : "${each.value.end_date}T00:00:00Z"
  }

  dynamic "notification" {
    for_each = coalesce(each.value.thresholds, [])

    content {
      enabled        = true
      threshold      = notification.value
      threshold_type = "Actual"
      operator       = "GreaterThan"
      contact_emails = each.value.contact_emails
    }
  }

  dynamic "notification" {
    for_each = coalesce(each.value.forecast_thresholds, [])

    content {
      enabled        = true
      threshold      = notification.value
      threshold_type = "Forecasted"
      operator       = "GreaterThan"
      contact_emails = each.value.contact_emails
    }
  }
}

data "azurerm_resource_group" "scope" {
  for_each = local.group_budgets

  name = each.value.resource_group_name
}

resource "azurerm_consumption_budget_resource_group" "this" {
  for_each = local.group_budgets

  name              = each.value.name
  resource_group_id = data.azurerm_resource_group.scope[each.key].id
  amount            = each.value.amount
  time_grain        = each.value.time_grain

  time_period {
    start_date = "${each.value.start_date}T00:00:00Z"
    end_date   = each.value.end_date == null ? null : "${each.value.end_date}T00:00:00Z"
  }

  dynamic "notification" {
    for_each = coalesce(each.value.thresholds, [])

    content {
      enabled        = true
      threshold      = notification.value
      threshold_type = "Actual"
      operator       = "GreaterThan"
      contact_emails = each.value.contact_emails
    }
  }

  dynamic "notification" {
    for_each = coalesce(each.value.forecast_thresholds, [])

    content {
      enabled        = true
      threshold      = notification.value
      threshold_type = "Forecasted"
      operator       = "GreaterThan"
      contact_emails = each.value.contact_emails
    }
  }
}
