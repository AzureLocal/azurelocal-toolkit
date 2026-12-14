// NAT gateway and its public IP address, for the outbound traffic of subnets (landing_zone.connectivity.nat_gateway).
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/nat-gateway/nat-overview
// Scripts: New-NatGateway.ps1 (phase 04, task 07). Terraform: modules/networking (azurerm_nat_gateway).
// Uses the Azure Verified Module (AVM) avm/res/network/nat-gateway, version 2.1.1 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/nat-gateway
// The AVM module creates the public IP address (Static) with the SKU of the gateway: a StandardV2 NAT gateway takes StandardV2 public IPs only,
// a Standard one Standard only (Microsoft Learn: Azure NAT Gateway SKUs). No availability zone is set (availabilityZone -1), as before.
// The subnets that use the gateway name its ID in virtual-network.bicep.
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

@description('landing_zone.connectivity.nat_gateway.idle_timeout_minutes, 4 to 120. 0 leaves the Azure default (4 minutes; the AVM module would otherwise set 5).')
@minValue(0)
@maxValue(120)
param idleTimeoutMinutes int = 0

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module natGateway 'br/public:avm/res/network/nat-gateway:2.1.1' = {
  name: 'avm-nat-gateway'
  params: {
    name: name
    location: location
    tags: tags
    natGatewaySku: sku
    availabilityZone: -1
    idleTimeoutInMinutes: idleTimeoutMinutes == 0 ? 4 : idleTimeoutMinutes
    publicIPAddresses: [
      {
        name: publicIpName
        skuName: sku
        publicIPAllocationMethod: 'Static'
        tags: tags
      }
    ]
    enableTelemetry: false
  }
}

output id string = natGateway.outputs.resourceId
