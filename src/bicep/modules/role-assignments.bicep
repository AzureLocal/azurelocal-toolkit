// Role assignments of one principal, by built-in role name, at the scope this module is deployed to (a resource group; see
// role-assignments-subscription.bicep for a subscription). Scripts: Set-DeploymentRoleAssignments.ps1, Set-EntraGroupRoleAssignments.ps1
// (phase 03, task 02). Terraform: modules/identity (azurerm_role_assignment).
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

resource assignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for role in roles: {
    name: guid(resourceGroup().id, principalId, role)
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', builtInRoleIds[role])
      principalId: principalId
      principalType: principalType
    }
  }
]
