// Role assignments of one principal, by built-in role name, on the subscription of the deployment (devops.authentication.roles).
// Scripts: Set-DeploymentRoleAssignments.ps1 (phase 03, task 02). Terraform: modules/identity (spn_subscription).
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

resource assignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for role in roles: {
    name: guid(subscription().id, principalId, role)
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', builtInRoleIds[role])
      principalId: principalId
      principalType: principalType
    }
  }
]
