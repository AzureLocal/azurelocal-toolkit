// Azure Bastion host and its public IP address (landing_zone.connectivity.bastion).
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/bastion/bastion-overview
// Scripts: New-AzureBastion.ps1 (phase 04, task 05). Terraform: modules/networking (azurerm_bastion_host).
// Uses the Azure Verified Module (AVM) avm/res/network/bastion-host, version 0.8.2 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/bastion-host
// The AVM module creates the public IP (Standard, Static; Microsoft Learn: About Azure Bastion configuration settings). The network needs a
// subnet named AzureBastionSubnet of /26 or larger.
targetScope = 'resourceGroup'

@description('Name of the virtual network that holds AzureBastionSubnet (landing_zone.connectivity.bastion.network).')
param virtualNetworkName string

@description('landing_zone.connectivity.bastion.name')
param name string

@description('landing_zone.connectivity.bastion.public_ip_name')
param publicIpName string

@description('landing_zone.connectivity.bastion.sku')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param sku string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module bastion 'br/public:avm/res/network/bastion-host:0.8.2' = {
  name: 'avm-bastion-host'
  params: {
    name: name
    location: location
    tags: tags
    virtualNetworkResourceId: resourceId('Microsoft.Network/virtualNetworks', virtualNetworkName)
    skuName: sku
    publicIPAddressObject: {
      name: publicIpName
      skuName: 'Standard'
      publicIPAllocationMethod: 'Static'
      tags: tags
    }
    enableTelemetry: false
  }
}

output id string = bastion.outputs.resourceId
