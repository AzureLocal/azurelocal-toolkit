// Azure Local instance (cluster) deployment from machines that are already registered with Azure Arc.
// Implementation guide: Part 4 (cluster deployment). The documented route of the toolkit is Microsoft's ARM quickstart template (create-cluster),
// built from infrastructure.yml by New-AzureLocalArmParameters.ps1 (config/azure/arm-templates). This module is the Bicep alternative from
// the Azure Verified Module (AVM) avm/res/azure-stack-hci/cluster, version 0.6.0 (exact pin, telemetry off), API Microsoft.AzureStackHCI 2026-10-01:
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/azure-stack-hci/cluster
// What it does not do (the AVM README says it deploys "an Azure Stack HCI Cluster on the provided Arc Machines"):
//   - It does not register the machines with Azure Arc. Register them first (Invoke-AzStackHciArcInitialization, phase 04 of the guide) and pass the
//     Arc machine resource IDs. No Bicep, ARM, Terraform or Ansible route for the registration is documented by Microsoft.
//   - The module has no Arc gateway parameter. The gateway is chosen when the machines are registered (Learn: Azure Arc gateway for Azure Local).
// Microsoft's documented route for the same task: https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
// Nothing here was deployed or validated against Azure. The module runs Validate and then Deploy by default; this file defaults to Validate
// only, so a first run changes nothing: set deploymentOperations to ['Validate', 'Deploy'] for the deployment.
targetScope = 'resourceGroup'

@description('cluster.name')
param clusterName string

@description('compute.cluster_arm_deployment.arc_node_resource_ids: resource IDs of the Arc machines of the nodes. The node names are the last segment of each ID.')
param arcNodeResourceIds array

@description('compute.cluster_arm_deployment.arm_naming_prefix: the prefix of the names of the resources the deployment creates.')
param namingPrefix string

@description('compute.cluster_arm_deployment.arm_custom_location (azure.custom_location): name of the custom location of the instance.')
param customLocationName string

@description('compute.cluster_arm_deployment.arm_domain_fqdn')
param domainFqdn string

@description('compute.cluster_arm_deployment.arm_ou_path')
param domainOuPath string

@description('compute.cluster_arm_deployment.arm_dns_servers')
param dnsServers array

@description('compute.cluster_arm_deployment.arm_default_gateway')
param defaultGateway string

@description('compute.cluster_arm_deployment.arm_subnet_mask')
param subnetMask string

@description('compute.cluster_arm_deployment.arm_starting_ip')
param startingIpAddress string

@description('compute.cluster_arm_deployment.arm_ending_ip')
param endingIpAddress string

@description('compute.cluster_arm_deployment.arm_key_vault_name')
param keyVaultName string

@description('cluster.witness.storage_account')
param witnessStorageAccountName string

@description('compute.cluster_arm_deployment.arm_intent_list: the network intents, in the shape of the AVM module (name, trafficType, adapter and the override flags).')
param networkIntents array

@description('compute.cluster_arm_deployment.arm_storage_network_list: the storage networks, in the shape of the AVM module (name, adapterName, vlan IDs).')
param storageNetworks array

@description('compute.cluster_arm_deployment.arm_storage_connectivity_switchless')
param storageConnectivitySwitchless bool = false

@description('azure.hci_resource_provider_object_id: object ID of the Azure Stack HCI resource provider service principal of the tenant.')
param hciResourceProviderObjectId string

@description('Operations the deployment runs: Validate, Deploy (a setting of the template). Validate only is the safe first run.')
param deploymentOperations array = [
  'Validate'
]

@description('Name of the deployment user (the lifecycle management user of the Active Directory preparation). A secret reference: resolved at run time.')
@secure()
param deploymentUser string = ''

@description('Password of the deployment user. A secret: pass it from the environment, never write it in a file.')
@secure()
param deploymentUserPassword string = ''

@description('Name of the local administrator of the machines. A secret reference: resolved at run time.')
@secure()
param localAdminUser string = ''

@description('Password of the local administrator. A secret: pass it from the environment, never write it in a file.')
@secure()
param localAdminPassword string = ''

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module cluster 'br/public:avm/res/azure-stack-hci/cluster:0.6.0' = {
  name: 'avm-azure-local-cluster'
  params: {
    name: clusterName
    location: location
    tags: tags
    hciResourceProviderObjectId: hciResourceProviderObjectId
    deploymentOperations: deploymentOperations
    deploymentUser: deploymentUser
    deploymentUserPassword: deploymentUserPassword
    localAdminUser: localAdminUser
    localAdminPassword: localAdminPassword
    deploymentSettings: {
      clusterNodeNames: map(arcNodeResourceIds, id => last(split(id, '/')))
      clusterWitnessStorageAccountName: witnessStorageAccountName
      customLocationName: customLocationName
      defaultGateway: defaultGateway
      deploymentPrefix: namingPrefix
      dnsServers: dnsServers
      domainFqdn: domainFqdn
      domainOUPath: domainOuPath
      endingIPAddress: endingIpAddress
      keyVaultName: keyVaultName
      networkIntents: any(networkIntents)
      startingIPAddress: startingIpAddress
      storageConnectivitySwitchless: storageConnectivitySwitchless
      storageNetworks: any(storageNetworks)
      subnetMask: subnetMask
    }
    enableTelemetry: false
  }
}

output clusterResourceId string = cluster.outputs.resourceId
output clusterName string = cluster.outputs.name
