// Example values only (fictional Contoso names, documentation address ranges 192.0.2.0/24, 198.51.100.0/24 and 203.0.113.0/24, the
// all-zero GUID as a placeholder). Replace them with the values of your infrastructure.yml. Secrets are never written here: the shared
// key and the certificate data are read from the environment of the process that compiles this file (readEnvironmentVariable); an unset
// variable is an empty value and the part that needs it is left out (no connection without a shared key, no certificate).
using '../main.foundation.bicep'

param location = 'eastus'
param tags = {
  environment: 'lab'
  owner: 'platform-team'
}
param subscriptionName = 'sub-contoso-connectivity'
param environmentClass = 'lab'
param outboundPath = 'arc_gateway'

param resourceGroups = [
  {
    name: 'rg-contoso-conn-01'
    subscription: 'sub-contoso-connectivity'
  }
  {
    name: 'rg-contoso-mgmt-01'
    subscription: 'sub-contoso-connectivity'
    tags: {
      workload: 'management'
    }
  }
]

param budgets = [
  {
    name: 'budget-contoso-conn-monthly'
    scope: 'subscription'
    amount: 1000
    timeGrain: 'Monthly'
    startDate: '2026-12-01'
    thresholds: [80, 100]
    forecastThresholds: [90]
    contactEmails: ['cloud-costs@example.com']
  }
]

param deploymentPrincipalObjectId = '00000000-0000-0000-0000-000000000000'
param subscriptionRoles = ['Reader']
param resourceGroupRoles = [
  {
    resourceGroup: 'rg-contoso-conn-01'
    roles: ['Contributor']
  }
]

param hubResourceGroup = 'rg-contoso-conn-01'
param hubNetworkName = 'vnet-contoso-hub-01'
param hubAddressSpace = ['198.51.100.0/24']
param hubDnsServers = ['192.0.2.4', '192.0.2.5']
param hubSubnets = [
  {
    name: 'GatewaySubnet'
    prefix: '198.51.100.0/27'
  }
  {
    name: 'AzureBastionSubnet'
    prefix: '198.51.100.64/26'
  }
  {
    name: 'snet-contoso-mgmt-01'
    prefix: '198.51.100.128/26'
    networkSecurityGroup: 'nsg-contoso-mgmt-01'
  }
]

param networkSecurityGroups = [
  {
    name: 'nsg-contoso-mgmt-01'
    rules: [
      {
        name: 'allow-rdp-from-onprem'
        priority: 100
        direction: 'Inbound'
        access: 'Allow'
        protocol: 'Tcp'
        sourceAddressPrefixes: ['192.0.2.0/24']
        sourcePortRanges: ['*']
        destinationAddressPrefixes: ['198.51.100.128/26']
        destinationPortRanges: ['3389']
        description: 'Allow RDP from the on-premises range'
      }
    ]
  }
]

param natGateway = {
  name: 'ng-contoso-hub-01'
  publicIpName: 'pip-contoso-ng-hub-01'
  sku: 'Standard'
  idleTimeoutMinutes: 10
  subnets: ['snet-contoso-mgmt-01']
}

param vpnGateway = {
  name: 'vpng-contoso-hub-01'
  sku: 'VpnGw1AZ'
  publicIpName: 'pip-contoso-vpng-hub-01'
  activeActive: false
  bgpAsn: 65515
  siteToSite: {
    connectionName: 'cn-contoso-dal-01'
    localGatewayName: 'lgw-contoso-dal-01'
    peerPublicIp: '203.0.113.1'
    peerAddressPrefixes: ['192.0.2.0/24']
    peerBgpAddress: '192.0.2.10'
    peerAsn: 65010
  }
  pointToSite: {
    addressPool: '203.0.113.128/25'
    authentication: 'entra_id'
    protocols: ['OpenVPN']
  }
}
param vpnSharedKey = readEnvironmentVariable('AZL_VPN_SHARED_KEY', '')
param vpnRootCertificateData = readEnvironmentVariable('AZL_VPN_ROOT_CERTIFICATE_DATA', '')

param bastion = {
  name: 'bas-contoso-hub-01'
  sku: 'Standard'
  publicIpName: 'pip-contoso-bas-hub-01'
}

param arcGatewayName = 'arcgw-contoso-01'
param arcGatewayResourceGroup = 'rg-contoso-mgmt-01'

param monitoringEnabled = true
param logAnalyticsWorkspaceName = 'log-contoso-mgmt-01'
param monitoringResourceGroup = 'rg-contoso-mgmt-01'
param logAnalyticsRetentionDays = 30
param actionGroupName = 'ag-contoso-ops-01'
param alertEmailAddresses = ['ops@example.com']

param keyVaults = [
  {
    name: 'kv-contoso-mgmt-01'
    resourceGroup: 'rg-contoso-mgmt-01'
    softDeleteRetentionDays: 90
    allowedIpRanges: ['203.0.113.0/24']
  }
]
