// Example values only (fictional Contoso names, documentation address ranges 192.0.2.0/24, 198.51.100.0/24 and 203.0.113.0/24, the
// all-zero GUID as a placeholder). Replace them with the values of your infrastructure.yml. Secrets are never written here: the names and
// passwords of the deployment user and of the local administrator are read from the environment of the process that compiles this file
// (readEnvironmentVariable); an unset variable is an empty value. The logical networks and the images are left out: list them in a second
// deployment, after the instance exists (the custom location is created by the Deploy operation).
using '../main.azure-local.bicep'

param location = 'eastus'
param tags = {
  environment: 'lab'
  owner: 'platform-team'
}
param clusterName = 'azlcontoso01'
param arcNodeResourceIds = [
  '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-azl-01/providers/Microsoft.HybridCompute/machines/azl-node-01'
  '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-azl-01/providers/Microsoft.HybridCompute/machines/azl-node-02'
]
param namingPrefix = 'azl01'
param customLocationName = 'cl-contoso-azl-01'
param domainFqdn = 'azl.contoso.example'
param domainOuPath = 'OU=azl01,DC=azl,DC=contoso,DC=example'
param dnsServers = [
  '192.0.2.10'
]
param defaultGateway = '192.0.2.1'
param subnetMask = '255.255.255.0'
param startingIpAddress = '192.0.2.100'
param endingIpAddress = '192.0.2.110'
param keyVaultName = 'kv-contoso-azl-01'
param witnessStorageAccountName = 'stcontosoazlwit01'
param networkIntents = [
  {
    name: 'ManagementCompute'
    trafficType: [
      'Management'
      'Compute'
    ]
    adapter: [
      'NIC1'
      'NIC2'
    ]
    overrideVirtualSwitchConfiguration: false
    overrideQosPolicy: false
    overrideAdapterProperty: false
  }
]
param storageNetworks = [
  {
    name: 'Storage1Network'
    adapterName: 'SMB1'
    vlan: '711'
  }
  {
    name: 'Storage2Network'
    adapterName: 'SMB2'
    vlan: '712'
  }
]
param hciResourceProviderObjectId = '00000000-0000-0000-0000-000000000000'
param deploymentUser = readEnvironmentVariable('AZL_DEPLOYMENT_USER', '')
param deploymentUserPassword = readEnvironmentVariable('AZL_DEPLOYMENT_USER_PASSWORD', '')
param localAdminUser = readEnvironmentVariable('AZL_LOCAL_ADMIN_USER', '')
param localAdminPassword = readEnvironmentVariable('AZL_LOCAL_ADMIN_PASSWORD', '')
