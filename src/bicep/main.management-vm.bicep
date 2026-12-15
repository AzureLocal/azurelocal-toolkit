// Windows management VM for the automation routes; the Terraform, Ansible and PowerShell tools run from it.
// https://learn.microsoft.com/azure/virtual-machines/windows/overview
// Deploy at resource group scope. Nothing here was deployed or validated against Azure.

targetScope = 'resourceGroup'

@description('Infrastructure key: management_vm.name.')
param name string

@description('Infrastructure key: azure.location.')
param location string = resourceGroup().location

@description('Infrastructure key: management_vm.size.')
param vmSize string = 'Standard_D4s_v5'

@description('Infrastructure key: management_vm.admin_username.')
param adminUsername string

@secure()
@description('Infrastructure key: management_vm.admin_password. Secret reference read by the caller.')
param adminPassword string

@description('Infrastructure key: management_vm.subnet_id.')
param subnetResourceId string

@description('Infrastructure key: management_vm.image_sku.')
param imageSku string = '2025-datacenter-azure-edition'

@allowed([
  'Premium_LRS'
  'StandardSSD_LRS'
  'Standard_LRS'
])
@description('Infrastructure key: management_vm.os_disk_type.')
param osDiskType string = 'Premium_LRS'

@description('Infrastructure key: tags.')
param tags object = {}

module vm 'modules/management-vm.bicep' = {
  name: 'management-vm'
  params: {
    name: name
    location: location
    vmSize: vmSize
    adminUsername: adminUsername
    adminPassword: adminPassword
    subnetResourceId: subnetResourceId
    imageSku: imageSku
    osDiskType: osDiskType
    tags: tags
  }
}

output name string = vm.outputs.name
output resourceId string = vm.outputs.resourceId
output principalId string = vm.outputs.principalId
