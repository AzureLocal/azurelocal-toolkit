// A guard, not a resource: the deployment fails here when management groups were left out of the tree.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/governance/management-groups/overview
// management-groups.bicep creates the groups level by level (six levels below the tenant root, the Azure limit). A group deeper than that,
// or in a parent loop, is placed on no level, and would be skipped silently. This module takes the number of such groups and accepts only 0.
targetScope = 'tenant'

@description('Number of landing_zone.management_groups[] entries that fit no level of the tree: deeper than six levels, or a parent chain that loops. Must be 0.')
@maxValue(0)
param unplacedManagementGroups int

output unplaced int = unplacedManagementGroups
