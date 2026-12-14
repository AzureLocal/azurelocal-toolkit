// Role assignments of one principal, by built-in role name, on the subscription of the deployment (devops.authentication.roles).
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/role-based-access-control/overview
// Scripts: Set-DeploymentRoleAssignments.ps1 (phase 03, task 02). Terraform: modules/identity (spn_subscription).
// Uses the Azure Verified Module (AVM) avm/res/authorization/role-assignment/sub-scope, version 0.1.1 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/authorization/role-assignment/sub-scope
// The AVM module knows only a few role names, so this file passes the role definition GUID of builtin-roles.bicep, which the module accepts.
// The assignment name is the same GUID as before (subscription, principal, role name), so a re-run finds the assignments it made earlier.
targetScope = 'subscription'

import { builtInRoleIds } from 'builtin-roles.bicep'

@description('Object ID of the principal (azure.automation_identity.object_id).')
param principalId string

@description('ServicePrincipal (a service principal or managed identity), Group or User.')
@allowed([
  'ServicePrincipal'
  'Group'
  'User'
])
param principalType string = 'ServicePrincipal'

@description('Names of the built-in roles (devops.authentication.roles).')
param roles array

module assignment 'br/public:avm/res/authorization/role-assignment/sub-scope:0.1.1' = [
  for (role, i) in roles: {
    name: 'avm-role-assignment-${i}'
    params: {
      name: guid(subscription().id, principalId, role)
      principalId: principalId
      principalType: principalType
      roleDefinitionIdOrName: builtInRoleIds[role]
      enableTelemetry: false
    }
  }
]
