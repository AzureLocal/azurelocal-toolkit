// Scenario: Azure foundation of one subscription — resource groups, budgets, role assignments, the hub network (virtual network, NSGs,
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/cloud-adoption-framework/ready/landing-zone/design-area/resource-org-management-groups
// NAT gateway, VPN gateway, Bastion), the Arc gateway, Log Analytics and the action group, and Key Vaults.
// Implementation guide: Azure foundation, phase 01 task 03 and 04, phase 03 (RBAC), phase 04 tasks 01 to 10, and the monitoring workspace.
// The same tasks have PowerShell scripts under scripts/deploy and a Terraform route under src/terraform: do not run two routes for the same
// resource. Deploy at subscription scope:
//   az deployment sub create --location <region> --template-file main.foundation.bicep --parameters parameters/foundation.example.bicepparam
// Every fact of the environment is a parameter without a default, taken from infrastructure.yml (the keys are in src/bicep/README.md).
// A parameter with a default is a setting of the template, or an optional part that is left out when the file does not list it.
targetScope = 'subscription'

import { resourceGroupType } from 'modules/resource-groups.bicep'
import { budgetType } from 'modules/cost-budgets.bicep'
import { nsgType } from 'modules/network-security-groups.bicep'
import { subnetType } from 'modules/virtual-network.bicep'

// ---------------------------------------------------------------------------------------------------------------------
// Types of the optional parts
// ---------------------------------------------------------------------------------------------------------------------
type natGatewayType = {
  @description('landing_zone.connectivity.nat_gateway.name')
  name: string
  @description('landing_zone.connectivity.nat_gateway.public_ip_name')
  publicIpName: string
  @description('landing_zone.connectivity.nat_gateway.sku')
  sku: ('Standard' | 'StandardV2')?
  @description('landing_zone.connectivity.nat_gateway.idle_timeout_minutes, 4 to 120.')
  idleTimeoutMinutes: int?
  @description('landing_zone.connectivity.nat_gateway.resource_group. Empty: the resource group of the hub network.')
  resourceGroup: string?
  @description('landing_zone.connectivity.nat_gateway.subnets: the subnets of the hub network that use the gateway.')
  subnets: string[]?
}

type siteToSiteType = {
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].connection_name')
  connectionName: string
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].local_gateway_name')
  localGatewayName: string
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_public_ip')
  peerPublicIp: string
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_address_prefixes')
  peerAddressPrefixes: string[]
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_bgp_address')
  peerBgpAddress: string?
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_asn')
  peerAsn: int?
}

type pointToSiteType = {
  @description('landing_zone.connectivity.vpn_gateway.point_to_site.address_pool')
  addressPool: string
  @description('landing_zone.connectivity.vpn_gateway.point_to_site.authentication')
  authentication: 'entra_id' | 'certificate'
  @description('landing_zone.connectivity.vpn_gateway.point_to_site.protocols')
  protocols: string[]?
  @description('landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate_name')
  rootCertificateName: string?
}

type vpnGatewayType = {
  @description('landing_zone.connectivity.vpn_gateway.name')
  name: string
  @description('landing_zone.connectivity.vpn_gateway.resource_group. Empty: the resource group of the hub network.')
  resourceGroup: string?
  @description('landing_zone.connectivity.vpn_gateway.sku')
  sku: string
  @description('landing_zone.connectivity.vpn_gateway.public_ip_name')
  publicIpName: string
  @description('landing_zone.connectivity.vpn_gateway.secondary_public_ip_name')
  secondaryPublicIpName: string?
  @description('landing_zone.connectivity.vpn_gateway.active_active')
  activeActive: bool?
  @description('landing_zone.connectivity.vpn_gateway.bgp_asn')
  bgpAsn: int?
  @description('landing_zone.connectivity.vpn_gateway.site_to_site[0]. The first connection only, as the Terraform route does.')
  siteToSite: siteToSiteType?
  @description('landing_zone.connectivity.vpn_gateway.point_to_site')
  pointToSite: pointToSiteType?
}

type bastionType = {
  @description('landing_zone.connectivity.bastion.name')
  name: string
  @description('landing_zone.connectivity.bastion.resource_group. Empty: the resource group of the hub network.')
  resourceGroup: string?
  @description('landing_zone.connectivity.bastion.sku')
  sku: 'Basic' | 'Standard' | 'Premium'
  @description('landing_zone.connectivity.bastion.public_ip_name')
  publicIpName: string
}

type keyVaultType = {
  @description('key_vaults[].name')
  name: string
  @description('key_vaults[].subscription_id. Empty: this subscription. A vault of another subscription is skipped.')
  subscriptionId: string?
  @description('key_vaults[].resource_group')
  resourceGroup: string
  @description('key_vaults[].soft_delete_retention_days, 7 to 90.')
  softDeleteRetentionDays: int
  @description('key_vaults[].allowed_ip_ranges')
  allowedIpRanges: string[]?
}

type resourceGroupRoleType = {
  @description('azure.automation_identity.resource_group_roles[].resource_group')
  resourceGroup: string
  @description('azure.automation_identity.resource_group_roles[].roles')
  roles: string[]
}

// ---------------------------------------------------------------------------------------------------------------------
// General
// ---------------------------------------------------------------------------------------------------------------------
@description('azure.location')
param location string

@description('tags')
param tags object = {}

@description('Name of the landing_zone.subscriptions[] entry this deployment targets (the subscription you deploy to).')
param subscriptionName string = ''

@description('scenario.environment_class: lab, test, dev, production or dmz.')
param environmentClass string

@description('scenario.outbound_path: how the machines reach Azure. The Arc gateway is created for arc_gateway and proxy_arc_gateway.')
@allowed([
  'direct'
  'proxy'
  'arc_gateway'
  'proxy_arc_gateway'
  'private_path'
])
param outboundPath string

// ---------------------------------------------------------------------------------------------------------------------
// Landing zone (phase 01)
// ---------------------------------------------------------------------------------------------------------------------
@description('landing_zone.resource_groups[]')
param resourceGroups resourceGroupType[]

@description('landing_zone.budgets[]')
param budgets budgetType[] = []

// ---------------------------------------------------------------------------------------------------------------------
// RBAC (phase 03)
// ---------------------------------------------------------------------------------------------------------------------
@description('azure.automation_identity.object_id. Empty: no role assignment.')
param deploymentPrincipalObjectId string = ''

@description('devops.authentication.roles: built-in role names on the subscription.')
param subscriptionRoles array = []

@description('azure.automation_identity.resource_group_roles[]')
param resourceGroupRoles resourceGroupRoleType[] = []

@description('azure.automation_identity.name. Empty: the managed identity is not created.')
param automationIdentityName string = ''

@description('azure.automation_identity.resource_group')
param automationIdentityResourceGroup string = ''

// ---------------------------------------------------------------------------------------------------------------------
// Hub network (phase 04)
// ---------------------------------------------------------------------------------------------------------------------
@description('landing_zone.networks[role=hub].resource_group. Empty: no hub network and none of the parts that need it.')
param hubResourceGroup string = ''

@description('landing_zone.networks[role=hub].name')
param hubNetworkName string = ''

@description('landing_zone.networks[role=hub].address_space')
param hubAddressSpace array = []

@description('landing_zone.networks[role=hub].dns_servers')
param hubDnsServers array = []

@description('landing_zone.networks[role=hub].subnets[]')
param hubSubnets subnetType[] = []

@description('landing_zone.network_security_groups[]')
param networkSecurityGroups nsgType[] = []

@description('landing_zone.connectivity.nat_gateway. Not set: no NAT gateway.')
param natGateway natGatewayType?

@description('landing_zone.connectivity.vpn_gateway. Not set: no VPN gateway.')
param vpnGateway vpnGatewayType?

@description('Shared key of the first site-to-site connection (landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key). A secret: pass it from the environment, never write it in a file.')
@secure()
param vpnSharedKey string = ''

@description('Public data of the point-to-site root certificate (landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate). A secret reference: resolve it at run time.')
@secure()
param vpnRootCertificateData string = ''

@description('landing_zone.connectivity.bastion. Not set: no Bastion host.')
param bastion bastionType?

@description('Resource group of the Arc gateway (networking.outbound.arc_gateway.resource_group, default azure.resource_group).')
param arcGatewayResourceGroup string = ''

@description('networking.outbound.arc_gateway.name')
param arcGatewayName string = ''

// ---------------------------------------------------------------------------------------------------------------------
// Monitoring and Key Vault
// ---------------------------------------------------------------------------------------------------------------------
@description('operations.monitoring.enabled')
param monitoringEnabled bool = true

@description('operations.monitoring.log_analytics_workspace. Empty: no workspace.')
param logAnalyticsWorkspaceName string = ''

@description('operations.monitoring.workspace_resource_group')
param monitoringResourceGroup string = ''

@description('operations.monitoring.retention_days. 0 leaves the Azure default.')
param logAnalyticsRetentionDays int = 0

@description('operations.monitoring.action_group. Empty: no action group.')
param actionGroupName string = ''

@description('operations.notifications.emails and operations.monitoring.alert_email, each address once.')
param alertEmailAddresses array = []

@description('key_vaults[]')
param keyVaults keyVaultType[] = []

// ---------------------------------------------------------------------------------------------------------------------
// Resource groups and budgets
// ---------------------------------------------------------------------------------------------------------------------
module landingZoneResourceGroups 'modules/resource-groups.bicep' = {
  name: 'foundation-resource-groups'
  params: {
    resourceGroups: resourceGroups
    subscriptionName: subscriptionName
    location: location
    tags: tags
  }
}

module costBudgets 'modules/cost-budgets.bicep' = if (!empty(budgets)) {
  name: 'foundation-cost-budgets'
  params: {
    budgets: budgets
    subscriptionName: subscriptionName
  }
  dependsOn: [landingZoneResourceGroups]
}

// ---------------------------------------------------------------------------------------------------------------------
// Role assignments
// ---------------------------------------------------------------------------------------------------------------------
module subscriptionRoleAssignments 'modules/role-assignments-subscription.bicep' = if (!empty(deploymentPrincipalObjectId) && !empty(subscriptionRoles)) {
  name: 'foundation-subscription-roles'
  params: {
    principalId: deploymentPrincipalObjectId
    roles: subscriptionRoles
  }
}

module resourceGroupRoleAssignments 'modules/role-assignments.bicep' = [
  for (item, i) in resourceGroupRoles: if (!empty(deploymentPrincipalObjectId)) {
    name: 'foundation-rg-roles-${i}'
    scope: resourceGroup(item.resourceGroup)
    params: {
      principalId: deploymentPrincipalObjectId
      roles: item.roles
    }
    dependsOn: [landingZoneResourceGroups]
  }
]

module automationIdentity 'modules/user-assigned-identity.bicep' = if (!empty(automationIdentityName)) {
  name: 'foundation-automation-identity'
  scope: resourceGroup(automationIdentityResourceGroup)
  params: {
    name: automationIdentityName
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

// ---------------------------------------------------------------------------------------------------------------------
// Hub network: NSGs and NAT gateway first (a subnet names them), then the network, then the gateways that need its subnets
// ---------------------------------------------------------------------------------------------------------------------
var deployNetwork = !empty(hubResourceGroup) && !empty(hubNetworkName)
var natResourceGroup = empty(natGateway.?resourceGroup) ? hubResourceGroup : natGateway.?resourceGroup ?? hubResourceGroup
var vpnResourceGroup = empty(vpnGateway.?resourceGroup) ? hubResourceGroup : vpnGateway.?resourceGroup ?? hubResourceGroup
var bastionResourceGroup = empty(bastion.?resourceGroup) ? hubResourceGroup : bastion.?resourceGroup ?? hubResourceGroup

module nsgs 'modules/network-security-groups.bicep' = if (deployNetwork && !empty(networkSecurityGroups)) {
  name: 'foundation-nsgs'
  scope: resourceGroup(hubResourceGroup)
  params: {
    networkSecurityGroups: networkSecurityGroups
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

module nat 'modules/nat-gateway.bicep' = if (deployNetwork && natGateway != null) {
  name: 'foundation-nat-gateway'
  scope: resourceGroup(natResourceGroup)
  params: {
    name: natGateway.?name ?? ''
    publicIpName: natGateway.?publicIpName ?? ''
    sku: natGateway.?sku ?? 'Standard'
    idleTimeoutMinutes: natGateway.?idleTimeoutMinutes ?? 0
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

var nsgList = nsgs.?outputs.networkSecurityGroups ?? []

module hubNetwork 'modules/virtual-network.bicep' = if (deployNetwork) {
  name: 'foundation-hub-network'
  scope: resourceGroup(hubResourceGroup)
  params: {
    name: hubNetworkName
    addressSpace: hubAddressSpace
    dnsServers: hubDnsServers
    subnets: hubSubnets
    networkSecurityGroupIds: toObject(nsgList, n => n.name, n => n.id)
    natGatewayId: nat.?outputs.id ?? ''
    natGatewaySubnets: natGateway.?subnets ?? []
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

module vpn 'modules/vpn-gateway.bicep' = if (deployNetwork && vpnGateway != null) {
  name: 'foundation-vpn-gateway'
  scope: resourceGroup(vpnResourceGroup)
  params: {
    virtualNetworkName: hubNetworkName
    name: vpnGateway.?name ?? ''
    sku: vpnGateway.?sku ?? ''
    publicIpName: vpnGateway.?publicIpName ?? ''
    secondaryPublicIpName: vpnGateway.?secondaryPublicIpName ?? ''
    activeActive: vpnGateway.?activeActive ?? false
    bgpAsn: vpnGateway.?bgpAsn ?? 0
    localGatewayName: vpnGateway.?siteToSite.?localGatewayName ?? ''
    localGatewayIp: vpnGateway.?siteToSite.?peerPublicIp ?? ''
    localAddressPrefixes: vpnGateway.?siteToSite.?peerAddressPrefixes ?? []
    peerAsn: vpnGateway.?siteToSite.?peerAsn ?? 0
    peerBgpAddress: vpnGateway.?siteToSite.?peerBgpAddress ?? ''
    connectionName: vpnGateway.?siteToSite.?connectionName ?? ''
    sharedKey: vpnSharedKey
    p2sAddressPool: vpnGateway.?pointToSite.?addressPool ?? ''
    p2sAuthentication: vpnGateway.?pointToSite.?authentication ?? 'entra_id'
    p2sProtocols: vpnGateway.?pointToSite.?protocols ?? ['OpenVPN']
    p2sRootCertificateName: vpnGateway.?pointToSite.?rootCertificateName ?? ''
    p2sRootCertificateData: vpnRootCertificateData
    location: location
    tags: tags
  }
  dependsOn: [hubNetwork]
}

module bastionHost 'modules/bastion.bicep' = if (deployNetwork && bastion != null) {
  name: 'foundation-bastion'
  scope: resourceGroup(bastionResourceGroup)
  params: {
    virtualNetworkName: hubNetworkName
    name: bastion.?name ?? ''
    publicIpName: bastion.?publicIpName ?? ''
    sku: bastion.?sku ?? 'Standard'
    location: location
    tags: tags
  }
  dependsOn: [hubNetwork]
}

// Arc gateway: only for the outbound paths that use it
var deployArcGateway = contains(['arc_gateway', 'proxy_arc_gateway'], outboundPath) && !empty(arcGatewayName)

module arcGateway 'modules/arc-gateway.bicep' = if (deployArcGateway) {
  name: 'foundation-arc-gateway'
  scope: resourceGroup(arcGatewayResourceGroup)
  params: {
    name: arcGatewayName
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

// ---------------------------------------------------------------------------------------------------------------------
// Monitoring, then Key Vault (its diagnostics go to the workspace)
// ---------------------------------------------------------------------------------------------------------------------
var deployMonitoring = monitoringEnabled && !empty(logAnalyticsWorkspaceName) && !empty(monitoringResourceGroup)

module monitoring 'modules/log-analytics.bicep' = if (deployMonitoring) {
  name: 'foundation-monitoring'
  scope: resourceGroup(monitoringResourceGroup)
  params: {
    workspaceName: logAnalyticsWorkspaceName
    retentionDays: logAnalyticsRetentionDays
    actionGroupName: actionGroupName
    alertEmailAddresses: alertEmailAddresses
    location: location
    tags: tags
  }
  dependsOn: [landingZoneResourceGroups]
}

var vaultsHere = filter(keyVaults, v => empty(v.?subscriptionId) || v.?subscriptionId == subscription().subscriptionId)

module vaults 'modules/key-vault.bicep' = [
  for (v, i) in vaultsHere: {
    name: 'foundation-key-vault-${i}'
    scope: resourceGroup(v.resourceGroup)
    params: {
      name: v.name
      softDeleteRetentionDays: v.softDeleteRetentionDays
      environmentClass: environmentClass
      allowedIpRanges: v.?allowedIpRanges ?? []
      logAnalyticsWorkspaceId: monitoring.?outputs.workspaceId ?? ''
      principalId: deploymentPrincipalObjectId
      location: location
      tags: tags
    }
    dependsOn: [landingZoneResourceGroups]
  }
]

output resourceGroupNames array = landingZoneResourceGroups.outputs.resourceGroupNames
output keyVaultIds array = [for (v, i) in vaultsHere: vaults[i].outputs.id]
