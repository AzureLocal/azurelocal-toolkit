// Key Vault: a Standard vault that authorizes data access with Azure RBAC (no access policies), with soft delete, optional purge
// protection, optional network rules and diagnostics, and the role assignments of the deployment principal on it.
// Scripts: Deploy-KeyVaults.ps1 (phase 04, task 10). Terraform: modules/identity (azurerm_key_vault).
// It never writes a secret: set a secret with Set-AzKeyVaultSecret as someone who holds Key Vault Secrets Officer on the vault.
targetScope = 'resourceGroup'

import { builtInRoleIds } from 'builtin-roles.bicep'

@description('key_vaults[].name')
param name string

@description('key_vaults[].soft_delete_retention_days, 7 to 90.')
@minValue(7)
@maxValue(90)
param softDeleteRetentionDays int

@description('scenario.environment_class: lab, test, dev, production or dmz. Purge protection is on except in lab, test and dev (the rule of Deploy-KeyVaults.ps1: it cannot be switched off once on).')
@allowed([
  'lab'
  'test'
  'dev'
  'production'
  'dmz'
])
param environmentClass string

@description('key_vaults[].allowed_ip_ranges. Empty keeps the Azure default (all networks); listed ranges close the vault to every other address.')
param allowedIpRanges array = []

@description('Traffic that passes the network rules: AzureServices (trusted Microsoft services) or None (a setting of the template).')
@allowed([
  'AzureServices'
  'None'
])
param networkBypass string = 'AzureServices'

@description('Resource ID of the Log Analytics workspace for diagnostics. Empty: no diagnostic setting.')
param logAnalyticsWorkspaceId string = ''

@description('Object ID of the principal that gets the roles of deploymentRoles on the vault (azure.automation_identity.object_id). Empty: no role assignment.')
param principalId string = ''

@description('ServicePrincipal, Group or User.')
@allowed([
  'ServicePrincipal'
  'Group'
  'User'
])
param principalType string = 'ServicePrincipal'

@description('Roles of the principal on the vault. The three Microsoft Learn lists for the identity that deploys Azure Local (Assign required permissions for Azure Local deployment).')
param deploymentRoles array = [
  'Key Vault Data Access Administrator'
  'Key Vault Secrets Officer'
  'Key Vault Contributor'
]

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

var removableEnvironmentClasses = ['lab', 'test', 'dev']
var purgeProtection = !contains(removableEnvironmentClasses, toLower(environmentClass))

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: softDeleteRetentionDays
    // Purge protection cannot be set to false: leave it out when it is off.
    enablePurgeProtection: purgeProtection ? true : null
    networkAcls: empty(allowedIpRanges)
      ? null
      : {
          bypass: networkBypass
          defaultAction: 'Deny'
          ipRules: map(allowedIpRanges, range => { value: range })
        }
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = if (!empty(logAnalyticsWorkspaceId)) {
  name: 'diag-${name}'
  scope: vault
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [
      {
        category: 'AuditEvent'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

resource roleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for role in empty(principalId) ? [] : deploymentRoles: {
    name: guid(vault.id, principalId, role)
    scope: vault
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', builtInRoleIds[role])
      principalId: principalId
      principalType: principalType
    }
  }
]

output id string = vault.id
output uri string = vault.properties.vaultUri
