// Resource groups of the landing zone.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/azure-resource-manager/management/manage-resource-groups-portal
// Scripts: Deploy-ResourceGroups.ps1 (phase 01, task 03). Terraform: modules/landing-zone (azurerm_resource_group).
// Uses the Azure Verified Module (AVM) avm/res/resources/resource-group, version 0.4.4 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/resources/resource-group
// This file translates the parameters of the toolkit (infrastructure.yml keys) to the parameters of the AVM module.
targetScope = 'subscription'

@export()
type resourceGroupType = {
  @description('Name of the resource group (landing_zone.resource_groups[].name).')
  name: string
  @description('Name of the subscription the group belongs to (landing_zone.resource_groups[].subscription). Empty: the group is for the subscription of this deployment.')
  subscription: string?
  @description('Azure region of the group (landing_zone.resource_groups[].location). Empty: the deployment location.')
  location: string?
  @description('Tags of this group only, merged over the file-level tags (landing_zone.resource_groups[].tags).')
  tags: object?
}

@description('landing_zone.resource_groups[]')
param resourceGroups resourceGroupType[]

@description('Name of the landing_zone.subscriptions[] entry this deployment targets. Entries of resourceGroups that name another subscription are skipped.')
param subscriptionName string = ''

@description('azure.location')
param location string

@description('tags (file level)')
param tags object = {}

var mine = filter(resourceGroups, g => empty(g.?subscription) || empty(subscriptionName) || g.?subscription == subscriptionName)

module groups 'br/public:avm/res/resources/resource-group:0.4.4' = [
  for (g, i) in mine: {
    name: 'avm-resource-group-${i}'
    params: {
      name: g.name
      location: empty(g.?location) ? location : g.?location ?? location
      tags: union(tags, g.?tags ?? {})
      enableTelemetry: false
    }
  }
]

output resourceGroupNames array = [for (g, i) in mine: groups[i].outputs.name]
