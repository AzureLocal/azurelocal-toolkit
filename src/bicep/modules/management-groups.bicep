// Management group hierarchy and the placement of subscriptions under it.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/governance/management-groups/overview
// Scripts: Deploy-ManagementGroups.ps1 (phase 01, task 01), Deploy-Subscriptions.ps1 and Invoke-SubscriptionMove-Orchestrated.ps1 (task 02).
// Terraform: modules/landing-zone. A group whose parent is not in the list (or has none) sits under that parent as it exists already
// (no parent: the tenant root group). Groups are created level by level: a management group tree has at most six levels below the tenant root.
// Uses two Azure Verified Modules (AVM), each pinned to an exact version with telemetry off:
//   avm/res/management/management-group              0.2.0  https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/management/management-group
//   avm/ptn/mgmt-groups/subscription-placement       0.3.1  https://github.com/Azure/bicep-registry-modules/tree/main/avm/ptn/mgmt-groups/subscription-placement
// What stays ours, and why:
//   - The tree logic (levels, parent resolution) and guard-management-group-tree.bicep: the AVM module creates one group; it knows no tree and
//     no limit on depth, so the six-level check stays here.
//   - The new subscription aliases (Microsoft.Subscription/aliases): no AVM resource module for an alias exists. The AVM pattern avm/ptn/lz/sub-vending
//     creates aliases, but together with networking, budgets and role assignments of its own; that is a different scope than this task.
//     The alias API stays at 2021-10-01 on purpose: it is the newest stable version; the newer 2024-08-01-preview and 2025-11-01-preview
//     are preview only (https://learn.microsoft.com/azure/templates/microsoft.subscription/aliases).
// The AVM group module cannot manage the tenant root group or change its display name (its README); this file never does either.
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

// The AVM group module deploys at management group scope; every group is deployed at the tenant root group, with its parent given by name.
var rootGroupId = tenant().tenantId

module treeGuard 'guard-management-group-tree.bicep' = {
  name: 'guard-management-group-tree'
  params: {
    unplacedManagementGroups: length(managementGroups) - placedCount
  }
}

module groupsLevel0 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level0: {
    name: 'avm-management-group-l0-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: empty(g.?parent) ? rootGroupId : g.?parent ?? rootGroupId
      enableTelemetry: false
    }
    dependsOn: [treeGuard]
  }
]

module groupsLevel1 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level1: {
    name: 'avm-management-group-l1-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: g.?parent ?? rootGroupId
      enableTelemetry: false
    }
    dependsOn: [groupsLevel0]
  }
]

module groupsLevel2 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level2: {
    name: 'avm-management-group-l2-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: g.?parent ?? rootGroupId
      enableTelemetry: false
    }
    dependsOn: [groupsLevel1]
  }
]

module groupsLevel3 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level3: {
    name: 'avm-management-group-l3-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: g.?parent ?? rootGroupId
      enableTelemetry: false
    }
    dependsOn: [groupsLevel2]
  }
]

module groupsLevel4 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level4: {
    name: 'avm-management-group-l4-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: g.?parent ?? rootGroupId
      enableTelemetry: false
    }
    dependsOn: [groupsLevel3]
  }
]

module groupsLevel5 'br/public:avm/res/management/management-group:0.2.0' = [
  for (g, i) in level5: {
    name: 'avm-management-group-l5-${i}'
    scope: managementGroup(rootGroupId)
    params: {
      name: g.name
      displayName: empty(g.?displayName) ? g.name : g.?displayName ?? g.name
      parentId: g.?parent ?? rootGroupId
      enableTelemetry: false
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

// Placement: each subscription that has an id and names a management group goes under that group (one AVM entry for each group).
var placedSubscriptions = filter(subscriptions, s => !empty(s.?id) && !empty(s.?managementGroup))
var placementGroups = union(map(placedSubscriptions, s => s.?managementGroup ?? ''), [])
var placements = map(placementGroups, mg => {
  managementGroupId: mg
  subscriptionIds: map(filter(placedSubscriptions, s => s.?managementGroup == mg), s => s.?id ?? '')
})

module placement 'br/public:avm/ptn/mgmt-groups/subscription-placement:0.3.1' = if (!empty(placements)) {
  name: 'avm-subscription-placement'
  params: {
    parSubscriptionPlacement: placements
    enableTelemetry: false
  }
  dependsOn: [
    groupsLevel0
    groupsLevel1
    groupsLevel2
    groupsLevel3
    groupsLevel4
    groupsLevel5
  ]
}

output managementGroupNames array = map(managementGroups, g => g.name)
output newSubscriptionAliasNames array = [for (s, i) in newSubscriptions: newSubscriptionAliases[i].name]
