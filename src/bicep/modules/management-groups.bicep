// Management group hierarchy and the placement of subscriptions under it.
// Scripts: Deploy-ManagementGroups.ps1 (phase 01, task 01), Deploy-Subscriptions.ps1 and Invoke-SubscriptionMove-Orchestrated.ps1 (task 02).
// Terraform: modules/landing-zone. A group whose parent is not in the list (or has none) sits under that parent as it exists already
// (no parent: the tenant root group). Groups are created level by level: a management group tree has at most six levels below the tenant root.
targetScope = 'tenant'

@export()
type managementGroupType = {
  @description('Name (id) of the management group (landing_zone.management_groups[].name).')
  name: string
  @description('Display name; empty uses the name (landing_zone.management_groups[].display_name).')
  displayName: string?
  @description('Name of the parent management group; empty is the tenant root group (landing_zone.management_groups[].parent).')
  parent: string?
}

@export()
type subscriptionType = {
  @description('Name of the subscription (landing_zone.subscriptions[].name).')
  name: string
  @description('Subscription id (a GUID). An entry without one and with a billing scope is created as a new subscription (landing_zone.subscriptions[].id).')
  id: string?
  @description('Name of the management group the subscription goes under (landing_zone.subscriptions[].management_group).')
  managementGroup: string?
  @description('Billing scope a new subscription is created under (landing_zone.subscriptions[].billing_scope).')
  billingScope: string?
  @description('Workload type of a new subscription, Production or DevTest (landing_zone.subscriptions[].workload).')
  workload: ('Production' | 'DevTest')?
}

@description('landing_zone.management_groups[]')
param managementGroups managementGroupType[] = []

@description('landing_zone.subscriptions[]')
param subscriptions subscriptionType[] = []

var groupNames = map(managementGroups, g => g.name)
var level0 = filter(managementGroups, g => !contains(groupNames, g.?parent ?? ''))
var level1 = filter(managementGroups, g => contains(map(level0, p => p.name), g.?parent ?? ''))
var level2 = filter(managementGroups, g => contains(map(level1, p => p.name), g.?parent ?? ''))
var level3 = filter(managementGroups, g => contains(map(level2, p => p.name), g.?parent ?? ''))
var level4 = filter(managementGroups, g => contains(map(level3, p => p.name), g.?parent ?? ''))
var level5 = filter(managementGroups, g => contains(map(level4, p => p.name), g.?parent ?? ''))
var placedCount = length(level0) + length(level1) + length(level2) + length(level3) + length(level4) + length(level5)

module treeGuard 'guard-management-group-tree.bicep' = {
  name: 'guard-management-group-tree'
  params: {
    unplacedManagementGroups: length(managementGroups) - placedCount
  }
}

resource groupsLevel0 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level0: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: empty(g.?parent) ? null : { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [treeGuard]
  }
]

resource groupsLevel1 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level1: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [groupsLevel0]
  }
]

resource groupsLevel2 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level2: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [groupsLevel1]
  }
]

resource groupsLevel3 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level3: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [groupsLevel2]
  }
]

resource groupsLevel4 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level4: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [groupsLevel3]
  }
]

resource groupsLevel5 'Microsoft.Management/managementGroups@2023-04-01' = [
  for g in level5: {
    name: g.name
    properties: {
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      details: { parent: { id: tenantResourceId('Microsoft.Management/managementGroups', g.?parent ?? '') } }
    }
    dependsOn: [groupsLevel4]
  }
]

// New subscriptions: an entry with no id and a billing scope (Deploy-Subscriptions.ps1). Their ids are known only after this deployment;
// put each id into landing_zone.subscriptions[].id and deploy again to place it under its management group.
var newSubscriptions = filter(subscriptions, s => empty(s.?id) && !empty(s.?billingScope))

resource newSubscriptionAliases 'Microsoft.Subscription/aliases@2021-10-01' = [
  for s in newSubscriptions: {
    name: s.name
    properties: {
      displayName: s.name
      workload: s.?workload ?? 'Production'
      billingScope: s.?billingScope ?? ''
    }
  }
]

// Placement: each subscription that has an id and names a management group goes under that group.
var placedSubscriptions = filter(subscriptions, s => !empty(s.?id) && !empty(s.?managementGroup))

resource placement 'Microsoft.Management/managementGroups/subscriptions@2023-04-01' = [
  for s in placedSubscriptions: {
    name: '${s.?managementGroup ?? ''}/${s.?id ?? ''}'
    dependsOn: [
      groupsLevel0
      groupsLevel1
      groupsLevel2
      groupsLevel3
      groupsLevel4
      groupsLevel5
    ]
  }
]

output managementGroupNames array = map(managementGroups, g => g.name)
output newSubscriptionAliasNames array = [for (s, i) in newSubscriptions: newSubscriptionAliases[i].name]
