# =============================================================================
# Monitoring Module — Log Analytics workspace and action group
# =============================================================================
# Azure Monitor work in this toolkit is the Log Analytics workspace, the data
# collection endpoint, the Azure Monitor Agent extension and the Azure Local
# Insights rule association (see scripts/deploy/05-operational-foundations).
# This module creates the workspace and the action group of the notification
# addresses. It creates no alert rule, no data collection endpoint and no
# data collection rule.
# =============================================================================

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # The Azure Verified Modules below use AzAPI.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  # The Azure Verified Modules take the resource group as an ID (parent_id), the module takes its name.
  resource_group_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}"
}

# -----------------------------------------------------------------------------
# Log Analytics Workspace
#   Module:  Azure/avm-res-operationalinsights-workspace/azurerm
#   Version: 0.7.0 (pinned exactly: a module below 1.0.0 may change in a minor release, AVM SNFR17)
#   Status:  Available in the AVM Terraform resource module index
#   Source:  https://registry.terraform.io/modules/Azure/avm-res-operationalinsights-workspace/azurerm/0.7.0
#            https://github.com/Azure/terraform-azurerm-avm-res-operationalinsights-workspace
# -----------------------------------------------------------------------------
module "log_analytics" {
  source  = "Azure/avm-res-operationalinsights-workspace/azurerm"
  version = "0.7.0"

  name      = var.workspace_name
  location  = var.location
  parent_id = local.resource_group_id

  log_analytics_workspace_sku               = var.sku
  log_analytics_workspace_retention_in_days = var.retention_days
  tags                                      = var.tags
  enable_telemetry                          = false
}

# -----------------------------------------------------------------------------
# Action Group — notification targets
#   Module:  Azure/avm-res-insights-actiongroup/azurerm
#   Version: 0.3.0 (pinned exactly)
#   Status:  Available in the AVM Terraform resource module index (first published 2026-10)
#   Source:  https://registry.terraform.io/modules/Azure/avm-res-insights-actiongroup/azurerm/0.3.0
#            https://github.com/Azure/terraform-azurerm-avm-res-insights-actiongroup
# -----------------------------------------------------------------------------
module "action_group" {
  source  = "Azure/avm-res-insights-actiongroup/azurerm"
  version = "0.3.0"

  name      = var.action_group_name
  parent_id = local.resource_group_id
  # Same rule as Deploy-ActionGroup.ps1: the letters and digits of the name, at most 12 characters (the Azure limit of an action group
  # short name), so the Terraform route and the script route make the same group.
  short_name = substr(replace(var.action_group_name, "/[^A-Za-z0-9]/", ""), 0, 12)
  # The group exists to send the notifications; a disabled group sends none.
  enabled = true
  # An action group is a global resource: azurerm creates it in global too (azurerm_monitor_action_group has no location).
  location                = var.location
  global_location_enabled = true

  email_receivers = {
    for index, address in var.alert_email_addresses : tostring(index) => {
      name          = "${var.email_receiver_name_prefix}${index}"
      email_address = address
    }
  }

  tags             = var.tags
  enable_telemetry = false
}
