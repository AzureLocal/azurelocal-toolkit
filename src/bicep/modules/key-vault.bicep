// Key Vault: a Standard vault that authorizes data access with Azure RBAC (no access policies), with soft delete, optional purge
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/key-vault/general/overview
// protection, optional network rules and diagnostics, and the role assignments of the deployment principal on it.
// Scripts: Deploy-KeyVaults.ps1 (phase 04, task 10). Terraform: modules/identity (azurerm_key_vault).
// Uses the Azure Verified Module (AVM) avm/res/key-vault/vault, version 0.15.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/key-vault/vault
// The module is given the Standard SKU (its default is Premium). Its role assignments take the role definition GUID of builtin-roles.bicep.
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

module vault 'br/public:avm/res/key-vault/vault:0.15.0' = {
  name: 'avm-key-vault'
  params: {
    name: name
    location: location
    tags: tags
    sku: 'standard'
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: softDeleteRetentionDays
    // Purge protection cannot be switched off once on; the module leaves the property out when it is false.
    enablePurgeProtection: purgeProtection
    networkAcls: empty(allowedIpRanges)
      ? null
      : {
          bypass: networkBypass
          defaultAction: 'Deny'
          ipRules: map(allowedIpRanges, range => { value: range })
        }
    diagnosticSettings: empty(logAnalyticsWorkspaceId)
      ? []
      : [
          {
            name: 'diag-${name}'
            workspaceResourceId: logAnalyticsWorkspaceId
            logCategoriesAndGroups: [
              {
                category: 'AuditEvent'
              }
            ]
            metricCategories: [
              {
                category: 'AllMetrics'
              }
            ]
          }
        ]
    roleAssignments: [
      for role in empty(principalId) ? [] : deploymentRoles: {
        // the same name as before (vault, principal, role), so a re-run finds the assignments it made earlier
        name: guid(resourceId('Microsoft.KeyVault/vaults', name), principalId, role)
        principalId: principalId
        principalType: principalType
        roleDefinitionIdOrName: builtInRoleIds[role]
      }
    ]
    enableTelemetry: false
  }
}

output id string = vault.outputs.resourceId
output uri string = vault.outputs.uri

