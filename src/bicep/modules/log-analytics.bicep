// Log Analytics workspace and the Azure Monitor action group of the notification addresses.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/azure-monitor/logs/log-analytics-workspace-overview
// Scripts: Deploy-LogAnalyticsWorkspace.ps1 (phase 05 operational foundations, monitoring task 01), Deploy-ActionGroup.ps1.
// Terraform: modules/monitoring. Creates no data collection endpoint, data collection rule or alert rule.
// Uses two Azure Verified Modules (AVM), each pinned to an exact version with telemetry off:
//   avm/res/operational-insights/workspace 0.16.2  https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/operational-insights/workspace
//   avm/res/insights/action-group          0.8.0   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/insights/action-group
targetScope = 'resourceGroup'
@description('operations.monitoring.log_analytics_workspace')
param workspaceName string

@description('operations.monitoring.retention_days, 30 to 730. 0 leaves the Azure default (30 days).')
@minValue(0)
@maxValue(730)
param retentionDays int = 0

@description('Pricing tier of the workspace. PerGB2018 is the pay-as-you-go tier Microsoft names for a new workspace (a setting of the template).')
param sku string = 'PerGB2018'

@description('operations.monitoring.action_group. Empty: no action group.')
param actionGroupName string = ''

@description('Addresses that receive the notifications of the action group (operations.monitoring.alert_email).')
param alertEmailAddresses array = []

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module workspace 'br/public:avm/res/operational-insights/workspace:0.16.2' = {
  name: 'avm-log-analytics-workspace'
  params: {
    name: workspaceName
    location: location
    tags: tags
    skuName: sku
    dataRetention: retentionDays == 0 ? 30 : retentionDays
    enableTelemetry: false
  }
}

// The short name is the letters and digits of the name, at most 12 characters (the Azure limit), as Deploy-ActionGroup.ps1 makes it.
var actionGroupShortName = take(replace(replace(replace(replace(actionGroupName, '-', ''), '_', ''), '.', ''), ' ', ''), 12)

module actionGroup 'br/public:avm/res/insights/action-group:0.8.0' = if (!empty(actionGroupName)) {
  name: 'avm-action-group'
  params: {
    name: actionGroupName
    groupShortName: actionGroupShortName
    location: 'global'
    tags: tags
    enabled: true
    emailReceivers: [
      for (address, i) in alertEmailAddresses: {
        name: 'email-${i}'
        emailAddress: address
      }
    ]
    enableTelemetry: false
  }
}

output workspaceId string = workspace.outputs.resourceId
output workspaceName string = workspace.outputs.name
