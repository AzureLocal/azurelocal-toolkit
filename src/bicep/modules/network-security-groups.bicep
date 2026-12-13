// Network security groups with their rules.
// Scripts: New-LandingZoneNsg.ps1 (phase 04, task 06). Terraform: modules/networking (azurerm_network_security_group, azurerm_network_security_rule).
// The association with a subnet is made by virtual-network.bicep (the subnet names its group).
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

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = [
  for g in networkSecurityGroups: {
    name: g.name
    location: location
    tags: tags
    properties: {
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
    }
  }
]

@description('Name and resource ID of each group. main.foundation.bicep turns it into an object by name for virtual-network.bicep.')
output networkSecurityGroups array = [
  for (g, i) in networkSecurityGroups: {
    name: g.name
    id: nsg[i].id
  }
]
