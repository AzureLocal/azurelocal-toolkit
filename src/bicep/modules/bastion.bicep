// Azure Bastion host and its public IP address (landing_zone.connectivity.bastion).
// Scripts: New-AzureBastion.ps1 (phase 04, task 05). Terraform: modules/networking (azurerm_bastion_host).
// The public IP must be Standard SKU and Static (Microsoft Learn: About Azure Bastion configuration settings). The network needs a subnet
// named AzureBastionSubnet of /26 or larger.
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

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: virtualNetworkName
}

resource bastionSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
  parent: vnet
  name: 'AzureBastionSubnet'
}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: publicIpName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource bastion 'Microsoft.Network/bastionHosts@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: sku
  }
  properties: {
    ipConfigurations: [
      {
        name: 'bastionIpConfig'
        properties: {
          subnet: {
            id: bastionSubnet.id
          }
          publicIPAddress: {
            id: publicIp.id
          }
        }
      }
    ]
  }
}

output id string = bastion.id
