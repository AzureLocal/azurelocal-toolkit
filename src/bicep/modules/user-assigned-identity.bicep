// User-assigned managed identity of the automation (azure.automation_identity, type managed identity).
// Scripts: New-AutomationManagedIdentity.ps1 (phase 03, task 01). Terraform: modules/identity (azurerm_user_assigned_identity).
// A service principal of an app registration is an Entra ID object, not an Azure resource: Bicep cannot create it.
targetScope = 'resourceGroup'

@description('azure.automation_identity.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: name
  location: location
  tags: tags
}

output id string = identity.id
output principalId string = identity.properties.principalId
output clientId string = identity.properties.clientId
