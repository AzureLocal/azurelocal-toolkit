// Azure built-in role definitions the Azure foundation assigns, by name.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/role-based-access-control/built-in-roles
// The names are the ones infrastructure.yml and the PowerShell scripts use; the IDs are the fixed GUIDs of Microsoft's built-in roles
// (Microsoft Learn: Azure built-in roles). Import with:  import { builtInRoleIds } from './builtin-roles.bicep'

@export()
var builtInRoleIds = {
  Owner: '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
  Contributor: 'b24988ac-6180-42a0-ab88-20f7382dd24c'
  Reader: 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
  'User Access Administrator': '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9'
  'Role Based Access Control Administrator': 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'
  'Key Vault Administrator': '00482a5a-887f-4fb3-b363-3b7fe8e74483'
  'Key Vault Data Access Administrator': '8b54135c-b56d-4d72-a534-26097cfdc8d8'
  'Key Vault Secrets Officer': 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
  'Key Vault Secrets User': '4633458b-17de-408a-b874-0445c86b69e6'
  'Key Vault Contributor': 'f25e0fa2-a7c8-4377-a976-54943a77a395'
  'Storage Account Contributor': '17d1049b-9a84-46fb-8f53-869881c3d3ab'
  'Network Contributor': '4d97b98b-1d4f-4787-a291-c67834d212e7'
  'Virtual Machine Contributor': '9980e02c-c2be-4d73-94e8-173b1dc7cf3c'
  'Managed Identity Operator': 'f1a07417-d97a-45cb-824c-7a7467783830'
  'Monitoring Contributor': '749f88d5-cbae-40b8-bcfc-e573ddc772fa'
  'Log Analytics Contributor': '92aaf0da-9dab-42b6-94a3-d43ce8d16293'
  'Cost Management Contributor': '434105ed-43f6-45c7-a02f-909b2ba83430'
  'Azure Stack HCI Administrator': 'bda0d508-adf1-4af0-9c28-88919fc3ae06'
  'Azure Stack HCI Device Management Role': '865ae368-6a45-4bd1-8fbf-0d5151f56fc1'
  'Azure Stack HCI VM Contributor': '874d1c73-6003-4e60-a13a-cb31ea190a85'
  'Azure Stack HCI VM Reader': '4b3fe76c-f777-4d24-a2d7-b027b0f7b273'
  'Azure Resource Bridge Deployment Role': '7b1f81f9-4196-4058-8aae-762e593270df'
  'Azure Connected Machine Onboarding': 'b64e21ea-ac4e-4cdf-9dc9-5b892992bee7'
  'Azure Connected Machine Resource Administrator': 'cd570a14-e51a-42ad-bac8-bafd67325302'
  'Azure Connected Machine Resource Manager': 'f5819b54-e033-4d82-ac66-4fec3cbf3f4c'
}
