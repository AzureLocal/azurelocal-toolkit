// Scenario: Azure Local instance in one resource group - the instance (cluster) deployed from machines that are already registered with Azure Arc,
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
// then, when the file lists them, the logical networks and the Azure Marketplace VM images of the instance.
// Implementation guide: Part 4 (cluster deployment) and phase 06 post deployment (tasks 06 and 08).
// This is the Bicep alternative. The documented route of the toolkit for the instance is still Microsoft's ARM quickstart template
// (Invoke-AzureLocalArmDeployment.ps1, config/azure/arm-templates); do not run two routes for the same instance. The PowerShell scripts
// New-LogicalNetwork.ps1 and New-VmImage.ps1 do the post deployment parts: do not run both for the same resource.
// Deploy at resource group scope (the group of the instance must exist). Nothing here was deployed or validated against Azure:
//   az deployment group create --resource-group <group> --template-file main.azure-local.bicep --parameters parameters/azure-local.example.bicepparam
// The instance module defaults to the Validate operation only, so a first run changes nothing. The logical networks and the images need the
// custom location of the instance, which exists only after the Deploy operation has run: list them in a second deployment, after the first
// one ran with deploymentOperations set to ['Validate', 'Deploy'].
// Every fact of the environment is a parameter without a default, taken from infrastructure.yml (the keys are in src/bicep/README.md).
targetScope = 'resourceGroup'

import { logicalNetworkType } from 'modules/azure-local-logical-networks.bicep'
import { vmImageType } from 'modules/azure-local-marketplace-images.bicep'

@description('cluster.name')
param clusterName string

@description('compute.cluster_arm_deployment.arc_node_resource_ids')
param arcNodeResourceIds array

@description('compute.cluster_arm_deployment.arm_naming_prefix')
param namingPrefix string

@description('azure.custom_location')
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

@description('compute.cluster_arm_deployment.arm_intent_list')
param networkIntents array

@description('compute.cluster_arm_deployment.arm_storage_network_list')
param storageNetworks array

@description('compute.cluster_arm_deployment.arm_storage_connectivity_switchless')
param storageConnectivitySwitchless bool = false

@description('azure.hci_resource_provider_object_id')
param hciResourceProviderObjectId string

@description('Operations the deployment runs: Validate, Deploy (a setting of the template). Validate only is the safe first run.')
param deploymentOperations array = [
  'Validate'
]

@description('Name of the deployment user. A secret reference: resolved at run time.')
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

@description('networking.logical_networks[]. Left out (empty) when the file does not list them.')
param logicalNetworks logicalNetworkType[] = []

@description('storage.vm_images[]. Left out (empty) when the file does not list them.')
param vmImages vmImageType[] = []

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module cluster 'modules/azure-local-cluster.bicep' = {
  name: 'azure-local-cluster'
  params: {
    clusterName: clusterName
    arcNodeResourceIds: arcNodeResourceIds
    namingPrefix: namingPrefix
    customLocationName: customLocationName
    domainFqdn: domainFqdn
    domainOuPath: domainOuPath
    dnsServers: dnsServers
    defaultGateway: defaultGateway
    subnetMask: subnetMask
    startingIpAddress: startingIpAddress
    endingIpAddress: endingIpAddress
    keyVaultName: keyVaultName
    witnessStorageAccountName: witnessStorageAccountName
    networkIntents: networkIntents
    storageNetworks: storageNetworks
    storageConnectivitySwitchless: storageConnectivitySwitchless
    hciResourceProviderObjectId: hciResourceProviderObjectId
    deploymentOperations: deploymentOperations
    deploymentUser: deploymentUser
    deploymentUserPassword: deploymentUserPassword
    localAdminUser: localAdminUser
    localAdminPassword: localAdminPassword
    location: location
    tags: tags
  }
}

module logicalNetworkDeployment 'modules/azure-local-logical-networks.bicep' = if (!empty(logicalNetworks)) {
  name: 'azure-local-logical-networks'
  params: {
    logicalNetworks: logicalNetworks
    customLocationName: customLocationName
    location: location
    tags: tags
  }
  dependsOn: [cluster]
}

module imageDeployment 'modules/azure-local-marketplace-images.bicep' = if (!empty(vmImages)) {
  name: 'azure-local-marketplace-images'
  params: {
    vmImages: vmImages
    customLocationName: customLocationName
    location: location
    tags: tags
  }
  dependsOn: [cluster]
}

output clusterResourceId string = cluster.outputs.clusterResourceId
