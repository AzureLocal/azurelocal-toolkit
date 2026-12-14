// Role assignments of one principal, by built-in role name, at the scope this module is deployed to (a resource group; see
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/role-based-access-control/overview
// role-assignments-subscription.bicep for a subscription). Scripts: Set-DeploymentRoleAssignments.ps1, Set-EntraGroupRoleAssignments.ps1
// (phase 03, task 02). Terraform: modules/identity (azurerm_role_assignment).
// Uses the Azure Verified Module (AVM) avm/res/authorization/role-assignment/rg-scope, version 0.1.1 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/authorization/role-assignment/rg-scope
// The AVM module knows only a few role names, so this file passes the role definition GUID of builtin-roles.bicep, which the module accepts.
// The assignment name is the same GUID as before (resource group, principal, role name), so a re-run finds the assignments it made earlier.
targetScope = 'resourceGroup'

import { builtInRoleIds } from 'builtin-roles.bicep'

@description('Object ID of the principal (azure.automation_identity.object_id, or the object id of an Entra group).')
param principalId string

@description('ServicePrincipal (a service principal or managed identity), Group or User.')
@allowed([
  'ServicePrincipal'
  'Group'
  'User'
])
param principalType string = 'ServicePrincipal'

@description('Names of the built-in roles (azure.automation_identity.resource_group_roles[].roles).')
param roles array

module assignment 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = [
  for (role, i) in roles: {
    name: 'avm-role-assignment-${i}'
    params: {
      name: guid(resourceGroup().id, principalId, role)
      principalId: principalId
      principalType: principalType
      roleDefinitionIdOrName: builtInRoleIds[role]
      enableTelemetry: false
    }
  }
]
