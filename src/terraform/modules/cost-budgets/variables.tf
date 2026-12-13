variable "budgets" {
  type = list(object({
    name                = string
    scope               = string
    subscription_id     = string
    resource_group_name = optional(string)
    amount              = number
    time_grain          = string
    start_date          = string
    end_date            = optional(string)
    thresholds          = optional(list(number))
    forecast_thresholds = optional(list(number))
    contact_emails      = list(string)
  }))
  description = "Cost Management budgets (landing_zone.budgets[]). scope is subscription or resource_group; subscription_id is the subscription the budget sits on (the module builds the scope from it); resource_group_name is required when scope is resource_group. start_date is the first day of a month (YYYY-MM-DD). Thresholds are percentages (1 to 1000); a budget has at most five notifications in all."

  validation {
    condition     = alltrue([for b in var.budgets : contains(["subscription", "resource_group"], b.scope)])
    error_message = "budgets[].scope must be subscription or resource_group."
  }
  validation {
    condition     = alltrue([for b in var.budgets : b.scope != "resource_group" || coalesce(b.resource_group_name, "") != ""])
    error_message = "A budget with scope resource_group needs resource_group_name."
  }
  validation {
    condition     = alltrue([for b in var.budgets : contains(["Monthly", "Quarterly", "Annually"], b.time_grain)])
    error_message = "budgets[].time_grain must be Monthly, Quarterly or Annually."
  }
  validation {
    condition     = alltrue([for b in var.budgets : length(coalesce(b.thresholds, [])) + length(coalesce(b.forecast_thresholds, [])) >= 1 && length(coalesce(b.thresholds, [])) + length(coalesce(b.forecast_thresholds, [])) <= 5])
    error_message = "Each budget needs 1 to 5 thresholds (actual and forecast together)."
  }
  validation {
    condition     = alltrue([for b in var.budgets : length(b.contact_emails) > 0])
    error_message = "Each budget needs at least one contact e-mail address."
  }
}
