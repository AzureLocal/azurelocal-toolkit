// Log Analytics workspace and the Azure Monitor action group of the notification addresses.
// Scripts: Deploy-LogAnalyticsWorkspace.ps1 (phase 05 operational foundations, monitoring task 01), Deploy-ActionGroup.ps1.
// Terraform: modules/monitoring. Creates no data collection endpoint, data collection rule or alert rule.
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

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: sku
    }
    retentionInDays: retentionDays == 0 ? null : retentionDays
  }
}

// The short name is the letters and digits of the name, at most 12 characters (the Azure limit), as Deploy-ActionGroup.ps1 makes it.
var actionGroupShortName = take(replace(replace(replace(replace(actionGroupName, '-', ''), '_', ''), '.', ''), ' ', ''), 12)

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = if (!empty(actionGroupName)) {
  name: actionGroupName
  location: 'global'
  tags: tags
  properties: {
    groupShortName: actionGroupShortName
    enabled: true
    emailReceivers: [
      for (address, i) in alertEmailAddresses: {
        name: 'email-${i}'
        emailAddress: address
      }
    ]
  }
}

output workspaceId string = workspace.id
output workspaceName string = workspace.name
