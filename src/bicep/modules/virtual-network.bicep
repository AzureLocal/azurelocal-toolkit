// Virtual network (the hub) with its subnets, network security group associations and NAT gateway association.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/virtual-network/concepts-and-best-practices
// Scripts: Deploy-VirtualNetworks.ps1 (phase 04, task 01). Terraform: modules/networking (azurerm_virtual_network, azurerm_subnet).
// Uses the Azure Verified Module (AVM) avm/res/network/virtual-network, version 0.10.2 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/virtual-network
// Deploy the network security groups and the NAT gateway first: a subnet names them by ID.
targetScope = 'resourceGroup'
@export()
type subnetType = {
  @description('Name of the subnet, for example GatewaySubnet or AzureBastionSubnet (landing_zone.networks[].subnets[].name).')
  name: string
  @description('Address range in CIDR form (landing_zone.networks[].subnets[].prefix).')
  prefix: string
  @description('Name of the network security group on the subnet (landing_zone.networks[].subnets[].network_security_group). Empty: none.')
  networkSecurityGroup: string?
}

@description('landing_zone.networks[].name')
param name string

@description('landing_zone.networks[].address_space')
param addressSpace array

@description('landing_zone.networks[].dns_servers. Empty: the Azure-provided DNS.')
param dnsServers array = []

@description('landing_zone.networks[].subnets[]')
param subnets subnetType[]

@description('Resource ID of each network security group by name (the output of network-security-groups.bicep).')
param networkSecurityGroupIds object = {}

@description('Resource ID of the NAT gateway (the output of nat-gateway.bicep). Empty: no NAT gateway.')
param natGatewayId string = ''

@description('Names of the subnets that use the NAT gateway (landing_zone.connectivity.nat_gateway.subnets).')
param natGatewaySubnets array = []

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module vnet 'br/public:avm/res/network/virtual-network:0.10.2' = {
  name: 'avm-virtual-network'
  params: {
    name: name
    location: location
    tags: tags
    addressPrefixes: addressSpace
    dnsServers: dnsServers
    subnets: [
      for s in subnets: {
        name: s.name
        addressPrefix: s.prefix
        networkSecurityGroupResourceId: empty(s.?networkSecurityGroup) || !contains(networkSecurityGroupIds, s.?networkSecurityGroup ?? '')
          ? null
          : networkSecurityGroupIds[s.?networkSecurityGroup ?? '']
        natGatewayResourceId: empty(natGatewayId) || !contains(natGatewaySubnets, s.name) ? null : natGatewayId
      }
    ]
    enableTelemetry: false
  }
}

output id string = vnet.outputs.resourceId
output name string = vnet.outputs.name
