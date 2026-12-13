// NAT gateway and its public IP address, for the outbound traffic of subnets (landing_zone.connectivity.nat_gateway).
// Scripts: New-NatGateway.ps1 (phase 04, task 07). Terraform: modules/networking (azurerm_nat_gateway).
// The public IP has the SKU of the gateway: a StandardV2 NAT gateway takes StandardV2 public IPs only, a Standard one Standard only
// (Microsoft Learn: Azure NAT Gateway SKUs). The subnets that use it name its ID in virtual-network.bicep.
targetScope = 'resourceGroup'

@description('landing_zone.connectivity.nat_gateway.name')
param name string

@description('landing_zone.connectivity.nat_gateway.public_ip_name')
param publicIpName string

@description('landing_zone.connectivity.nat_gateway.sku')
@allowed([
  'Standard'
  'StandardV2'
])
param sku string = 'Standard'

@description('landing_zone.connectivity.nat_gateway.idle_timeout_minutes, 4 to 120. 0 leaves the Azure default (4 minutes).')
@minValue(0)
@maxValue(120)
param idleTimeoutMinutes int = 0

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: publicIpName
  location: location
  tags: tags
  sku: {
    name: sku
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource natGateway 'Microsoft.Network/natGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: sku
  }
  properties: {
    idleTimeoutInMinutes: idleTimeoutMinutes == 0 ? null : idleTimeoutMinutes
    publicIpAddresses: [
      {
        id: publicIp.id
      }
    ]
  }
}

output id string = natGateway.id
