// User-assigned managed identity of the automation (azure.automation_identity, type managed identity).
// Microsoft Learn (source of this file): https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/overview
// Scripts: New-AutomationManagedIdentity.ps1 (phase 03, task 01). Terraform: modules/identity (azurerm_user_assigned_identity).
// Uses the Azure Verified Module (AVM) avm/res/managed-identity/user-assigned-identity, version 0.6.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/managed-identity/user-assigned-identity
// A service principal of an app registration is an Entra ID object, not an Azure resource: Bicep cannot create it.
targetScope = 'resourceGroup'

@description('azure.automation_identity.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module identity 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'avm-user-assigned-identity'
  params: {
    name: name
    location: location
    tags: tags
    enableTelemetry: false
  }
}

output id string = identity.outputs.resourceId
output principalId string = identity.outputs.principalId
output clientId string = identity.outputs.clientId
