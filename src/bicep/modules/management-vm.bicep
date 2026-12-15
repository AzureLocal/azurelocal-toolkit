// Windows management VM for PowerShell and RSAT tools, accessed through Azure Bastion.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/virtual-machines/windows/overview
// Scripts: Install-ManagementVmTools.ps1 (runs on the VM after deployment). Terraform: none.
// Uses the Azure Verified Module (AVM) avm/res/compute/virtual-machine, version 0.16.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/compute/virtual-machine
// management_vm.resource_group is the resource group selected by the caller for this deployment.
targetScope = 'resourceGroup'

@description('management_vm.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('management_vm.size')
param vmSize string = 'Standard_D4s_v5'

@description('management_vm.admin_username')
param adminUsername string

@secure()
@description('management_vm.admin_password (secret reference read by the caller)')
param adminPassword string

@description('management_vm.subnet_id')
param subnetResourceId string

@description('management_vm.image_sku')
param imageSku string = '2025-datacenter-azure-edition'

@description('management_vm.os_disk_type')
param osDiskType string = 'Premium_LRS'

@description('tags')
param tags object = {}

@description('management_vm.name (optional VM encryption-at-host setting; no separate infrastructure key)')
param enableEncryptionAtHost bool = false

@description('management_vm.name (optional availability zone; -1 means no zone; no separate infrastructure key)')
param zone int = -1

module vm 'br/public:avm/res/compute/virtual-machine:0.16.0' = {
  name: 'avm-management-vm'
  params: {
    name: name
    location: location
    tags: tags
    enableTelemetry: false
    vmSize: vmSize
    osType: 'Windows'
    adminUsername: adminUsername
    adminPassword: adminPassword
    imageReference: {
      publisher: 'MicrosoftWindowsServer'
      offer: 'WindowsServer'
      sku: imageSku
      version: 'latest'
    }
    osDisk: {
      managedDisk: {
        storageAccountType: osDiskType
      }
    }
    managedIdentities: {
      systemAssigned: true
    }
    nicConfigurations: [
      {
        name: '${name}-nic'
        ipConfigurations: [
          {
            name: 'ipconfig1'
            subnetResourceId: subnetResourceId
          }
        ]
      }
    ]
    encryptionAtHost: enableEncryptionAtHost
    availabilityZone: zone
  }
}

output name string = vm.outputs.name
output resourceId string = vm.outputs.resourceId
output principalId string = vm.outputs.?systemAssignedMIPrincipalId ?? ''
