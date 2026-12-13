// VPN gateway, local network gateway, site-to-site connection and the point-to-site configuration of the hub.
// Scripts: Deploy-VpnGateway.ps1, New-VpnConnection.ps1, Configure-P2sVpn.ps1 (phase 04, tasks 02 to 04).
// Terraform: modules/networking (azurerm_virtual_network_gateway, azurerm_local_network_gateway, azurerm_virtual_network_gateway_connection).
// A VPN gateway takes Standard SKU public IPs assigned as Static, two of them in active-active mode (Microsoft Learn: About active-active
// mode VPN gateways). The hub network needs a subnet named GatewaySubnet. A gateway takes 30 to 45 minutes to create.
targetScope = 'resourceGroup'

@description('Name of the virtual network that holds GatewaySubnet (landing_zone.connectivity.vpn_gateway.network).')
param virtualNetworkName string

@description('landing_zone.connectivity.vpn_gateway.name')
param name string

@description('landing_zone.connectivity.vpn_gateway.sku, an AZ SKU such as VpnGw1AZ.')
param sku string

@description('landing_zone.connectivity.vpn_gateway.public_ip_name')
param publicIpName string

@description('landing_zone.connectivity.vpn_gateway.secondary_public_ip_name; needed when activeActive is true.')
param secondaryPublicIpName string = ''

@description('landing_zone.connectivity.vpn_gateway.active_active')
param activeActive bool = false

@description('landing_zone.connectivity.vpn_gateway.bgp_asn. 0 switches BGP off.')
param bgpAsn int = 0

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].local_gateway_name. Empty: no site-to-site connection.')
param localGatewayName string = ''

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_public_ip')
param localGatewayIp string = ''

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_address_prefixes')
param localAddressPrefixes array = []

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_asn. 0: none.')
param peerAsn int = 0

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_bgp_address')
param peerBgpAddress string = ''

@description('landing_zone.connectivity.vpn_gateway.site_to_site[0].connection_name')
param connectionName string = ''

@description('Routing weight of the connection (a setting of the template).')
param routingWeight int = 0

@description('Shared key of the connection (landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key, resolved from Key Vault at run time). Empty: the connection is not created.')
@secure()
param sharedKey string = ''

@description('landing_zone.connectivity.vpn_gateway.point_to_site.address_pool. Empty: no point-to-site.')
param p2sAddressPool string = ''

@description('landing_zone.connectivity.vpn_gateway.point_to_site.authentication')
@allowed([
  'entra_id'
  'certificate'
])
param p2sAuthentication string = 'entra_id'

@description('landing_zone.connectivity.vpn_gateway.point_to_site.protocols')
param p2sProtocols array = [
  'OpenVPN'
]

@description('landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate_name')
param p2sRootCertificateName string = ''

@description('Public certificate data of the root certificate (landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate, resolved from Key Vault at run time).')
@secure()
param p2sRootCertificateData string = ''

@description('Application ID of the Azure VPN Client, the audience of Entra ID authentication (Microsoft Learn: Configure P2S VPN gateway for Microsoft Entra ID authentication).')
param azureVpnClientApplication string = 'c632b3df-fb67-4d84-bdcf-b95ad541b5c8'

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

var p2sEnabled = !empty(p2sAddressPool)
var bgpEnabled = bgpAsn != 0
var publicIpNames = activeActive ? [publicIpName, secondaryPublicIpName] : [publicIpName]
var tenantId = tenant().tenantId

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: virtualNetworkName
}

resource gatewaySubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
  parent: vnet
  name: 'GatewaySubnet'
}

resource publicIps 'Microsoft.Network/publicIPAddresses@2024-05-01' = [
  for ipName in publicIpNames: {
    name: ipName
    location: location
    tags: tags
    sku: {
      name: 'Standard'
    }
    properties: {
      publicIPAllocationMethod: 'Static'
    }
  }
]

// The generation follows the SKU (Microsoft Learn: VPN Gateway SKUs): VpnGw1AZ is Generation1, VpnGw2AZ and above are Generation2.
resource gateway 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    vpnGatewayGeneration: sku == 'VpnGw1AZ' ? 'Generation1' : 'Generation2'
    sku: {
      name: sku
      tier: sku
    }
    activeActive: activeActive
    enableBgp: bgpEnabled
    bgpSettings: bgpEnabled ? { asn: bgpAsn } : null
    ipConfigurations: [
      for (ipName, i) in publicIpNames: {
        name: i == 0 ? 'vnetGatewayConfig' : 'vnetGatewayConfig${i + 1}'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: gatewaySubnet.id
          }
          publicIPAddress: {
            id: publicIps[i].id
          }
        }
      }
    ]
    vpnClientConfiguration: p2sEnabled
      ? {
          vpnClientAddressPool: {
            addressPrefixes: [p2sAddressPool]
          }
          vpnClientProtocols: p2sProtocols
          vpnAuthenticationTypes: [p2sAuthentication == 'entra_id' ? 'AAD' : 'Certificate']
          aadTenant: p2sAuthentication == 'entra_id' ? '${environment().authentication.loginEndpoint}${tenantId}' : null
          aadIssuer: p2sAuthentication == 'entra_id' ? 'https://sts.windows.net/${tenantId}/' : null
          aadAudience: p2sAuthentication == 'entra_id' ? azureVpnClientApplication : null
          vpnClientRootCertificates: p2sAuthentication == 'certificate'
            ? [
                {
                  name: p2sRootCertificateName
                  properties: {
                    publicCertData: p2sRootCertificateData
                  }
                }
              ]
            : []
        }
      : null
  }
}

resource localGateway 'Microsoft.Network/localNetworkGateways@2024-05-01' = if (!empty(localGatewayName)) {
  name: localGatewayName
  location: location
  tags: tags
  properties: {
    gatewayIpAddress: localGatewayIp
    localNetworkAddressSpace: {
      addressPrefixes: localAddressPrefixes
    }
    bgpSettings: bgpEnabled && peerAsn != 0
      ? {
          asn: peerAsn
          bgpPeeringAddress: peerBgpAddress
        }
      : null
  }
}

// IPsec is the connection type of a site-to-site VPN (the others are VNet-to-VNet and ExpressRoute).
resource connection 'Microsoft.Network/connections@2024-05-01' = if (!empty(localGatewayName) && !empty(connectionName) && !empty(sharedKey)) {
  name: connectionName
  location: location
  tags: tags
  properties: {
    connectionType: 'IPsec'
    virtualNetworkGateway1: {
      id: gateway.id
      properties: {}
    }
    localNetworkGateway2: {
      id: localGateway.id
      properties: {}
    }
    sharedKey: sharedKey
    enableBgp: bgpEnabled
    routingWeight: routingWeight
  }
}

output id string = gateway.id
