// Virtual network (the hub) with its subnets, network security group associations and NAT gateway association.
// Scripts: Deploy-VirtualNetworks.ps1 (phase 04, task 01). Terraform: modules/networking (azurerm_virtual_network, azurerm_subnet).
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

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: addressSpace
    }
    dhcpOptions: empty(dnsServers) ? null : { dnsServers: dnsServers }
    subnets: [
      for s in subnets: {
        name: s.name
        properties: {
          addressPrefix: s.prefix
          networkSecurityGroup: empty(s.?networkSecurityGroup) || !contains(networkSecurityGroupIds, s.?networkSecurityGroup ?? '')
            ? null
            : { id: networkSecurityGroupIds[s.?networkSecurityGroup ?? ''] }
          natGateway: empty(natGatewayId) || !contains(natGatewaySubnets, s.name) ? null : { id: natGatewayId }
        }
      }
    ]
  }
}

output id string = vnet.id
output name string = vnet.name
