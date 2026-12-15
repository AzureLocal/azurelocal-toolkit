using '../main.management-vm.bicep'
// Example values only: fictional names, documentation address ranges 192.0.2.x, 198.51.100.x and 203.0.113.x,
// and the all-zero GUID as the subscription placeholder.
// The admin password is never written here; it comes from the compiling process's environment. It has no default: the compile fails when AZL_MANAGEMENT_VM_ADMIN_PASSWORD is not set.

param location = 'eastus'
param tags = {
  environment: 'lab'
  owner: 'platform-team'
}
param name = 'vm-mgmt-01'
param vmSize = 'Standard_D4s_v5'
param adminUsername = 'mgmtadmin'
param adminPassword = readEnvironmentVariable('AZL_MANAGEMENT_VM_ADMIN_PASSWORD')
param subnetResourceId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-example-mgmt-01/providers/Microsoft.Network/virtualNetworks/vnet-example-01/subnets/snet-example-mgmt'
param imageSku = '2025-datacenter-azure-edition'
param osDiskType = 'Premium_LRS'
