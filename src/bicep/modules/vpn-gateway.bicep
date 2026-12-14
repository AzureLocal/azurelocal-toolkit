// VPN gateway, local network gateway, site-to-site connection and the point-to-site configuration of the hub.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/vpn-gateway/tutorial-site-to-site-portal
// Scripts: Deploy-VpnGateway.ps1, New-VpnConnection.ps1, Configure-P2sVpn.ps1 (phase 04, tasks 02 to 04).
// Terraform: modules/networking (azurerm_virtual_network_gateway, azurerm_local_network_gateway, azurerm_virtual_network_gateway_connection).
// Uses three Azure Verified Modules (AVM), each pinned to an exact version with telemetry off:
//   avm/res/network/virtual-network-gateway 0.14.0  https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/virtual-network-gateway
//   avm/res/network/local-network-gateway   0.4.0   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/local-network-gateway
//   avm/res/network/connection              0.1.7   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/network/connection
// The AVM gateway module creates the public IP address or addresses (Standard, static, zone redundant by its default; the AZ SKUs need that).
// It takes the mode as one setting (active-active or active-passive, with or without BGP), which this file derives from activeActive and bgpAsn.
// Differences from the template this one replaced, all from what the AVM module can set:
//   - Point-to-site with certificate authentication: the module sets no client protocol list, so p2sProtocols applies to Entra ID authentication only.
//   - The module names the public IP of an active-active gateway from secondaryPublicIpName, and adds a third public IP when a point-to-site
//     address pool is set on an active-active gateway (see its README).
// A VPN gateway takes 30 to 45 minutes to create. The hub network needs a subnet named GatewaySubnet.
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
var tenantId = tenant().tenantId

// The generation follows the SKU (Microsoft Learn: VPN Gateway SKUs): VpnGw1AZ is Generation1, VpnGw2AZ and above are Generation2.
module gateway 'br/public:avm/res/network/virtual-network-gateway:0.14.0' = {
  name: 'avm-virtual-network-gateway'
  params: {
    name: name
    location: location
    tags: tags
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    skuName: sku
    vpnGatewayGeneration: sku == 'VpnGw1AZ' ? 'Generation1' : 'Generation2'
    virtualNetworkResourceId: resourceId('Microsoft.Network/virtualNetworks', virtualNetworkName)
    primaryPublicIPName: publicIpName
    clusterSettings: activeActive
      ? (bgpEnabled
          ? {
              clusterMode: 'activeActiveBgp'
              asn: bgpAsn
              secondPipName: empty(secondaryPublicIpName) ? null : secondaryPublicIpName
            }
          : {
              clusterMode: 'activeActiveNoBgp'
              secondPipName: empty(secondaryPublicIpName) ? null : secondaryPublicIpName
            })
      : (bgpEnabled
          ? {
              clusterMode: 'activePassiveBgp'
              asn: bgpAsn
            }
          : {
              clusterMode: 'activePassiveNoBgp'
            })
    vpnClientAddressPoolPrefix: p2sEnabled ? p2sAddressPool : ''
    vpnClientAadConfiguration: p2sEnabled && p2sAuthentication == 'entra_id'
      ? {
          aadTenant: '${environment().authentication.loginEndpoint}${tenantId}'
          aadIssuer: 'https://sts.windows.net/${tenantId}/'
          aadAudience: azureVpnClientApplication
          vpnAuthenticationTypes: ['AAD']
          // the values of p2sProtocols are IkeV2, SSTP and OpenVPN; the parameter is an untyped array in the toolkit
          vpnClientProtocols: any(p2sProtocols)
        }
      : null
    clientRootCertificates: p2sEnabled && p2sAuthentication == 'certificate'
      ? [
          {
            name: p2sRootCertificateName
            publicCertData: p2sRootCertificateData
          }
        ]
      : []
    enableTelemetry: false
  }
}

module localGateway 'br/public:avm/res/network/local-network-gateway:0.4.0' = if (!empty(localGatewayName)) {
  name: 'avm-local-network-gateway'
  params: {
    name: localGatewayName
    location: location
    tags: tags
    localGatewayPublicIpAddress: localGatewayIp
    localNetworkAddressSpace: {
      addressPrefixes: localAddressPrefixes
    }
    bgpSettings: bgpEnabled && peerAsn != 0
      ? {
          localAsn: peerAsn
          localBgpPeeringAddress: peerBgpAddress
        }
      : null
    enableTelemetry: false
  }
}

// IPsec is the connection type of a site-to-site VPN (the others are VNet-to-VNet and ExpressRoute).
module connection 'br/public:avm/res/network/connection:0.1.7' = if (!empty(localGatewayName) && !empty(connectionName) && !empty(sharedKey)) {
  name: 'avm-connection'
  params: {
    name: connectionName
    location: location
    tags: tags
    connectionType: 'IPsec'
    virtualNetworkGateway1: {
      id: gateway.outputs.resourceId
    }
    localNetworkGateway2ResourceId: localGateway.?outputs.resourceId ?? ''
    vpnSharedKey: sharedKey
    enableBgp: bgpEnabled
    routingWeight: routingWeight
    enableTelemetry: false
  }
}

output id string = gateway.outputs.resourceId

