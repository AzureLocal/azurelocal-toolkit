// Resource groups of the landing zone.
// Scripts: Deploy-ResourceGroups.ps1 (phase 01, task 03). Terraform: modules/landing-zone (azurerm_resource_group).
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

resource groups 'Microsoft.Resources/resourceGroups@2024-03-01' = [
  for g in mine: {
    name: g.name
    location: empty(g.?location) ? location : g.?location ?? location
    tags: union(tags, g.?tags ?? {})
  }
]

output resourceGroupNames array = [for (g, i) in mine: groups[i].name]
