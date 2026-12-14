// Azure Local logical networks: how the network interfaces of Azure Local virtual machines connect to the physical network.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/azure-local/manage/create-logical-networks
// Scripts: New-LogicalNetwork.ps1 and New-LogicalNetwork.azcli.ps1 (phase 06 post deployment, task 08).
// Uses the Azure Verified Module (AVM) avm/res/azure-stack-hci/logical-network, version 0.3.1 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/azure-stack-hci/logical-network
// Deploy it after the instance exists: it needs the custom location of the instance and the name of the virtual switch of the nodes.
// A network entry with enabled false is skipped. Static networks need addressPrefix, gateway, dnsServers, vlanId and an address pool
// (Microsoft Learn: Create logical networks for Azure Local VMs). Nothing here was deployed against Azure.
targetScope = 'resourceGroup'

@export()
type logicalNetworkType = {
  @description('Name of the logical network (networking.logical_networks[].name).')
  name: string
  @description('false skips the network (networking.logical_networks[].enabled). Empty: enabled.')
  enabled: bool?
  @description('Static or Dynamic (networking.logical_networks[].ip_allocation_method). Empty: Static, as the scripts do.')
  ipAllocationMethod: ('Static' | 'Dynamic')?
  @description('VLAN ID, 0 for untagged (networking.logical_networks[].vlan_id).')
  vlanId: int?
  @description('Address range in CIDR form (networking.logical_networks[].address_prefix). Static networks.')
  addressPrefix: string?
  @description('Default gateway (networking.logical_networks[].gateway). Static networks.')
  gateway: string?
  @description('DNS servers (networking.logical_networks[].dns_servers). Static networks.')
  dnsServers: string[]?
  @description('First address of the pool (networking.logical_networks[].ip_pool.start). Static networks.')
  ipPoolStart: string?
  @description('Last address of the pool (networking.logical_networks[].ip_pool.end). Static networks.')
  ipPoolEnd: string?
  @description('Name of the virtual switch of the nodes (networking.logical_networks[].vm_switch_name).')
  vmSwitchName: string
}

@description('networking.logical_networks[]')
param logicalNetworks logicalNetworkType[]

@description('azure.custom_location: name of the custom location of the instance, in this resource group.')
param customLocationName string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

var enabledNetworks = filter(logicalNetworks, n => n.?enabled ?? true)
var customLocationResourceId = resourceId('Microsoft.ExtendedLocation/customLocations', customLocationName)

module logicalNetwork 'br/public:avm/res/azure-stack-hci/logical-network:0.3.1' = [
  for (n, i) in enabledNetworks: {
    name: 'avm-logical-network-${i}'
    params: {
      name: n.name
      location: location
      tags: tags
      customLocationResourceId: customLocationResourceId
      vmSwitchName: n.vmSwitchName
      ipAllocationMethod: n.?ipAllocationMethod ?? 'Static'
      vlanId: n.?vlanId ?? 0
      addressPrefix: n.?addressPrefix
      defaultGateway: n.?gateway
      dnsServers: n.?dnsServers
      ipPools: empty(n.?ipPoolStart) ? [] : [
        {
          start: n.?ipPoolStart ?? ''
          end: n.?ipPoolEnd ?? ''
        }
      ]
      routeName: '${n.name}-default-route'
      enableTelemetry: false
    }
  }
]

output logicalNetworkIds array = [for (n, i) in enabledNetworks: logicalNetwork[i].outputs.resourceId]
