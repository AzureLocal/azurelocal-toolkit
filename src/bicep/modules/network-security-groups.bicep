// Network security groups with their rules.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/virtual-network/network-security-groups-overview
// Scripts: New-LandingZoneNsg.ps1 (phase 04, task 06). Terraform: modules/networking (azurerm_network_security_group, azurerm_network_security_rule).
// Uses the Azure Verified Module (AVM) avm/res/network/network-security-group, version 0.5.4 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/network-security-group
// The association with a subnet is made by virtual-network.bicep (the subnet names its group).
// As the AVM module documents, the rules given replace all custom rules of the group on each deployment.
targetScope = 'resourceGroup'
@export()
type nsgRuleType = {
  @description('Name of the rule (landing_zone.network_security_groups[].rules[].name).')
  name: string
  @description('Priority, 100 to 4096 (rules[].priority).')
  priority: int
  @description('Inbound or Outbound (rules[].direction).')
  direction: 'Inbound' | 'Outbound'
  @description('Allow or Deny (rules[].access).')
  access: 'Allow' | 'Deny'
  @description('*, Tcp, Udp, Icmp, Esp or Ah (rules[].protocol).')
  protocol: ('*' | 'Tcp' | 'Udp' | 'Icmp' | 'Esp' | 'Ah')?
  @description('Source addresses, CIDR ranges or service tags (rules[].source_address_prefixes).')
  sourceAddressPrefixes: string[]?
  @description('Source ports (rules[].source_port_ranges).')
  sourcePortRanges: string[]?
  @description('Destination addresses, CIDR ranges or service tags (rules[].destination_address_prefixes).')
  destinationAddressPrefixes: string[]?
  @description('Destination ports (rules[].destination_port_ranges).')
  destinationPortRanges: string[]
  @description('Text of the rule (rules[].description).')
  description: string?
}

@export()
type nsgType = {
  @description('Name of the group (landing_zone.network_security_groups[].name).')
  name: string
  @description('Rules of the group (landing_zone.network_security_groups[].rules[]).')
  rules: nsgRuleType[]?
}

@description('landing_zone.network_security_groups[]')
param networkSecurityGroups nsgType[]

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module nsg 'br/public:avm/res/network/network-security-group:0.5.4' = [
  for (g, i) in networkSecurityGroups: {
    name: 'avm-nsg-${i}'
    params: {
      name: g.name
      location: location
      tags: tags
      securityRules: [
        for r in g.?rules ?? []: {
          name: r.name
          properties: {
            priority: r.priority
            direction: r.direction
            access: r.access
            protocol: r.?protocol ?? '*'
            sourceAddressPrefixes: r.?sourceAddressPrefixes ?? ['*']
            sourcePortRanges: r.?sourcePortRanges ?? ['*']
            destinationAddressPrefixes: r.?destinationAddressPrefixes ?? ['*']
            destinationPortRanges: r.destinationPortRanges
            description: r.?description
          }
        }
      ]
      enableTelemetry: false
    }
  }
]

@description('Name and resource ID of each group. main.foundation.bicep turns it into an object by name for virtual-network.bicep.')
output networkSecurityGroups array = [
  for (g, i) in networkSecurityGroups: {
    name: g.name
    id: nsg[i].outputs.resourceId
  }
]
