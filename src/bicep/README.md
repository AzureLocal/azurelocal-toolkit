# Bicep for the Azure foundation

Bicep templates for the Azure side of the Implementation guide, Part 2 (Azure foundation). They are a third route to the same tasks the PowerShell scripts (`scripts/deploy/02-azure-foundation`) and the Terraform modules (`src/terraform`) already do. Do not run two routes for the same resource.

Every fact of an environment (name, address, SKU, resource group) is a parameter with no default, and each one comes from a key of `infrastructure.yml`. A parameter with a default is a setting of the template (for example the Key Vault SKU), or an optional part that is left out when the file does not list it. The registry (`config/variables/schema/master-registry.yaml`) defines every key. The tables below say which key feeds which parameter; a test (`tests/bicep/Bicep.Tests.ps1`) checks that every key named here exists in the registry.

Full guide: [docs/bicep.md](../../docs/bicep.md).

## Layout

```text
src/bicep/
|-- README.md                          This file: layout and the parameter-to-key mapping
|-- main.management-groups.bicep       Scenario, tenant scope: management groups, new subscriptions, subscription placement
|-- main.foundation.bicep              Scenario, subscription scope: resource groups, budgets, RBAC, hub network, Arc gateway, monitoring, Key Vault
|-- main.management-vm.bicep           Scenario, resource group scope: Windows management VM for the automation routes (AVM compute/virtual-machine), system-assigned identity, no client secret
|-- main.azure-local.bicep             Scenario, resource group scope (Bicep alternative, Part 4 and phase 06): Azure Local instance, logical networks, Marketplace images
|-- modules/                           One module for each part (the mains call them)
|   |-- builtin-roles.bicep            Built-in role names to role definition IDs (exported variable)
|   |-- management-groups.bicep        Management group tree (six levels), new subscription aliases, subscription placement
|   |-- guard-management-group-tree.bicep   Fails the deployment when a group fits no level
|   |-- resource-groups.bicep
|   |-- cost-budgets.bicep
|   |-- role-assignments-subscription.bicep   Role assignments on the subscription
|   |-- role-assignments.bicep         Role assignments on a resource group
|   |-- user-assigned-identity.bicep
|   |-- network-security-groups.bicep
|   |-- nat-gateway.bicep
|   |-- virtual-network.bicep
|   |-- vpn-gateway.bicep              VPN gateway, local network gateway, site-to-site connection, point-to-site
|   |-- management-vm.bicep            Windows management VM (AVM avm/res/compute/virtual-machine), system-assigned managed identity, no client secret
|   |-- bastion.bicep
|   |-- arc-gateway.bicep
|   |-- azure-local-cluster.bicep      Azure Local instance (AVM avm/res/azure-stack-hci/cluster) from machines already registered with Azure Arc
|   |-- azure-local-logical-networks.bicep   Logical networks of the instance (AVM avm/res/azure-stack-hci/logical-network)
|   |-- azure-local-marketplace-images.bicep Marketplace VM images of the instance (AVM avm/res/azure-stack-hci/marketplace-gallery-image)
|   |-- log-analytics.bicep            Workspace and action group
|   `-- key-vault.bicep
`-- parameters/                        Example parameter files (.bicepparam), fictional Contoso names, documentation address ranges
    |-- management-groups.example.bicepparam
    |-- foundation.example.bicepparam
    |-- management-vm.example.bicepparam   Windows management VM, example values only
    `-- azure-local.example.bicepparam
```

## Build

```powershell
bicep build ./src/bicep/main.foundation.bicep --stdout > $null
bicep build-params ./src/bicep/parameters/foundation.example.bicepparam --stdout > $null
bicep lint ./src/bicep/main.foundation.bicep
```

`az bicep build --file ...` does the same when only the Azure CLI is installed (`az bicep install` downloads the binary; no sign-in). The Pester test `tests/bicep/Bicep.Tests.ps1` builds every `.bicep` and `.bicepparam` file here. `scripts/tools/qa/Test-BicepCode.ps1` builds and lints every file under `src`.

## Deploy

See [docs/bicep.md](../../docs/bicep.md#deploy). Nothing here runs a deployment, and no test contacts Azure.

## Secrets

A secret is never in a parameter file. The VPN shared key (`vpnSharedKey`) and the point-to-site root certificate data (`vpnRootCertificateData`) are `@secure()` parameters. The example parameter file reads them with `readEnvironmentVariable` (`AZL_VPN_SHARED_KEY`, `AZL_VPN_ROOT_CERTIFICATE_DATA`) and an unset variable leaves the part out. Resolve the `keyvault://` reference of the file into the environment variable yourself, in the session that deploys.

## What Bicep does not cover

| Task | Why | Use instead |
|---|---|---|
| Register resource providers (phase 02) | Registering a provider is an action, not a resource: Bicep and ARM have no resource type for it | `Register-ResourceProviders.ps1`, or the Terraform route |
| Verify provider registration (phase 02) | A check, not a deployment | `Test-ResourceProviders.ps1` |
| Create the deployment service principal, Entra security groups (phase 03) | They are Entra ID objects, not Azure resources. The user-assigned managed identity variant is covered (`user-assigned-identity.bicep`) | `New-AzureLocalDeploymentServicePrincipal.ps1`, `New-EntraSecurityGroups.ps1` |
| Entra group role assignments (phase 03, task 02) | The group object IDs are created by the Entra script; pass an object ID to the role assignment modules | `Set-EntraGroupRoleAssignments.ps1` |
| Management VMs (phase 04, task 11), virtual network peering, route tables, Azure Policy, PIM and Conditional Access | Not written | the scripts and the Terraform modules `compute` and `security` |
| The Azure Local cluster deployment (Part 4) | The documented route is Microsoft's quickstart ARM template. `main.azure-local.bicep` is a Bicep alternative built on the Azure Verified Module of the instance; it was not deployed or validated against Azure, and it does not register the machines with Azure Arc | [config/azure/arm-templates](../../config/azure/arm-templates/README.md) |

## Parameter mapping

The table of each file lists every `param` of it. Keys with a `[]` are entries of a list; `[role=hub]` picks the network of that role. The object parameters (NAT gateway, VPN gateway, Bastion, Key Vaults, budgets) take the members of the key as properties in camelCase (`public_ip_name` is `publicIpName`); the type of the parameter lists them in `main.foundation.bicep`.

### `main.management-groups.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `managementGroups` | `managementGroupType[]` | `landing_zone.management_groups[]` |
| `subscriptions` | `subscriptionType[]` | `landing_zone.subscriptions[]` |

### `main.foundation.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |
| `subscriptionName` | `string` | `landing_zone.subscriptions[].name` (the entry this deployment targets) |
| `environmentClass` | `string` | `scenario.environment_class` |
| `outboundPath` | `string` | `scenario.outbound_path` |
| `resourceGroups` | `resourceGroupType[]` | `landing_zone.resource_groups[]` |
| `budgets` | `budgetType[]` | `landing_zone.budgets[]` |
| `deploymentPrincipalObjectId` | `string` | `azure.automation_identity.object_id` |
| `subscriptionRoles` | `array` | `devops.authentication.roles` |
| `resourceGroupRoles` | `resourceGroupRoleType[]` | `azure.automation_identity.resource_group_roles[]` |
| `automationIdentityName` | `string` | `azure.automation_identity.name` |
| `automationIdentityResourceGroup` | `string` | `azure.automation_identity.resource_group` |
| `hubResourceGroup` | `string` | `landing_zone.networks[role=hub].resource_group` |
| `hubNetworkName` | `string` | `landing_zone.networks[role=hub].name` |
| `hubAddressSpace` | `array` | `landing_zone.networks[role=hub].address_space` |
| `hubDnsServers` | `array` | `landing_zone.networks[role=hub].dns_servers` |
| `hubSubnets` | `subnetType[]` | `landing_zone.networks[role=hub].subnets[]` (name, prefix, network_security_group) |
| `networkSecurityGroups` | `nsgType[]` | `landing_zone.network_security_groups[]` |
| `natGateway` | `natGatewayType?` | `landing_zone.connectivity.nat_gateway` (the object: name, public_ip_name, sku, idle_timeout_minutes, resource_group, subnets) |
| `vpnGateway` | `vpnGatewayType?` | `landing_zone.connectivity.vpn_gateway` (the object: name, resource_group, sku, public_ip_name, secondary_public_ip_name, active_active, bgp_asn, site_to_site[0], point_to_site) |
| `vpnSharedKey` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key` (a secret reference: resolved at run time) |
| `vpnRootCertificateData` | `string` | `landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate` (a secret reference: resolved at run time) |
| `bastion` | `bastionType?` | `landing_zone.connectivity.bastion` (the object: name, resource_group, sku, public_ip_name) |
| `arcGatewayResourceGroup` | `string` | `networking.outbound.arc_gateway.resource_group`, `azure.resource_group` |
| `arcGatewayName` | `string` | `networking.outbound.arc_gateway.name` |
| `monitoringEnabled` | `bool` | `operations.monitoring.enabled` |
| `logAnalyticsWorkspaceName` | `string` | `operations.monitoring.log_analytics_workspace` |
| `monitoringResourceGroup` | `string` | `operations.monitoring.workspace_resource_group` |
| `logAnalyticsRetentionDays` | `int` | `operations.monitoring.retention_days` |
| `actionGroupName` | `string` | `operations.monitoring.action_group` |
| `alertEmailAddresses` | `array` | `operations.notifications.emails`, `operations.monitoring.alert_email` |
| `keyVaults` | `keyVaultType[]` | `key_vaults[]` (name, subscription_id, resource_group, soft_delete_retention_days, allowed_ip_ranges) |

### `main.management-vm.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `management_vm.name` |
| `location` | `string` | `azure.location` |
| `vmSize` | `string` | `management_vm.size` |
| `adminUsername` | `string` | `management_vm.admin_username` |
| `adminPassword` | `string` (secure) | `management_vm.admin_password` (a secret reference the caller reads; never a value in a file) |
| `subnetResourceId` | `string` | `management_vm.subnet_id` |
| `imageSku` | `string` | `management_vm.image_sku` |
| `osDiskType` | `string` | `management_vm.os_disk_type` |
| `tags` | `object` | `tags` |

### `main.azure-local.bicep`

The parameters that feed the instance module have the same keys as the table of `modules/azure-local-cluster.bicep` below; the two lists feed the other two modules.

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `clusterName` | `string` | `cluster.name` |
| `arcNodeResourceIds` | `array` | `compute.cluster_arm_deployment.arc_node_resource_ids` |
| `namingPrefix` | `string` | `compute.cluster_arm_deployment.arm_naming_prefix` |
| `customLocationName` | `string` | `azure.custom_location` |
| `domainFqdn` | `string` | `compute.cluster_arm_deployment.arm_domain_fqdn` |
| `domainOuPath` | `string` | `compute.cluster_arm_deployment.arm_ou_path` |
| `dnsServers` | `array` | `compute.cluster_arm_deployment.arm_dns_servers` |
| `defaultGateway` | `string` | `compute.cluster_arm_deployment.arm_default_gateway` |
| `subnetMask` | `string` | `compute.cluster_arm_deployment.arm_subnet_mask` |
| `startingIpAddress` | `string` | `compute.cluster_arm_deployment.arm_starting_ip` |
| `endingIpAddress` | `string` | `compute.cluster_arm_deployment.arm_ending_ip` |
| `keyVaultName` | `string` | `compute.cluster_arm_deployment.arm_key_vault_name` |
| `witnessStorageAccountName` | `string` | `cluster.witness.storage_account` |
| `networkIntents` | `array` | `compute.cluster_arm_deployment.arm_intent_list` |
| `storageNetworks` | `array` | `compute.cluster_arm_deployment.arm_storage_network_list` |
| `storageConnectivitySwitchless` | `bool` | `compute.cluster_arm_deployment.arm_storage_connectivity_switchless` |
| `hciResourceProviderObjectId` | `string` | `azure.hci_resource_provider_object_id` |
| `deploymentOperations` | `array` | setting of the template (Validate only is the safe first run) |
| `deploymentUser` | `string` | a secret reference: resolved at run time |
| `deploymentUserPassword` | `string` | a secret: pass it from the environment |
| `localAdminUser` | `string` | a secret reference: resolved at run time |
| `localAdminPassword` | `string` | a secret: pass it from the environment |
| `logicalNetworks` | `logicalNetworkType[]` | `networking.logical_networks[]` (left out when empty) |
| `vmImages` | `vmImageType[]` | `storage.vm_images[]` (left out when empty) |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/arc-gateway.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `networking.outbound.arc_gateway.name` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/azure-local-cluster.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `clusterName` | `string` | `cluster.name` |
| `arcNodeResourceIds` | `array` | `compute.cluster_arm_deployment.arc_node_resource_ids` |
| `namingPrefix` | `string` | `compute.cluster_arm_deployment.arm_naming_prefix` |
| `customLocationName` | `string` | `compute.cluster_arm_deployment.arm_custom_location`, `azure.custom_location` |
| `domainFqdn` | `string` | `compute.cluster_arm_deployment.arm_domain_fqdn` |
| `domainOuPath` | `string` | `compute.cluster_arm_deployment.arm_ou_path` |
| `dnsServers` | `array` | `compute.cluster_arm_deployment.arm_dns_servers` |
| `defaultGateway` | `string` | `compute.cluster_arm_deployment.arm_default_gateway` |
| `subnetMask` | `string` | `compute.cluster_arm_deployment.arm_subnet_mask` |
| `startingIpAddress` | `string` | `compute.cluster_arm_deployment.arm_starting_ip` |
| `endingIpAddress` | `string` | `compute.cluster_arm_deployment.arm_ending_ip` |
| `keyVaultName` | `string` | `compute.cluster_arm_deployment.arm_key_vault_name` |
| `witnessStorageAccountName` | `string` | `cluster.witness.storage_account` |
| `networkIntents` | `array` | `compute.cluster_arm_deployment.arm_intent_list` |
| `storageNetworks` | `array` | `compute.cluster_arm_deployment.arm_storage_network_list` |
| `storageConnectivitySwitchless` | `bool` | `compute.cluster_arm_deployment.arm_storage_connectivity_switchless` |
| `hciResourceProviderObjectId` | `string` | `azure.hci_resource_provider_object_id` |
| `deploymentOperations` | `array` | setting of the template (Validate only is the safe first run) |
| `deploymentUser` | `string` | a secret reference: resolved at run time (the lifecycle management user of the Active Directory preparation) |
| `deploymentUserPassword` | `string` | a secret: pass it from the environment |
| `localAdminUser` | `string` | a secret reference: resolved at run time |
| `localAdminPassword` | `string` | a secret: pass it from the environment |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/azure-local-logical-networks.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `logicalNetworks` | `logicalNetworkType[]` | `networking.logical_networks[]` (name, enabled, ip_allocation_method, vlan_id, address_prefix, gateway, dns_servers, ip_pool.start, ip_pool.end, vm_switch_name) |
| `customLocationName` | `string` | `azure.custom_location` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/azure-local-marketplace-images.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `vmImages` | `vmImageType[]` | `storage.vm_images[]` (name, publisher, offer, sku, version, os_type, storage_path) |
| `customLocationName` | `string` | `azure.custom_location` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/bastion.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `virtualNetworkName` | `string` | `landing_zone.connectivity.bastion.network` |
| `name` | `string` | `landing_zone.connectivity.bastion.name` |
| `publicIpName` | `string` | `landing_zone.connectivity.bastion.public_ip_name` |
| `sku` | `string` | `landing_zone.connectivity.bastion.sku` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/cost-budgets.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `budgets` | `budgetType[]` | `landing_zone.budgets[]` |
| `subscriptionName` | `string` | `landing_zone.subscriptions[].name` (the entry this deployment targets) |
| `defaultStartDate` | `string` | setting of the template (first day of the month of the deployment) |

### `modules/guard-management-group-tree.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `unplacedManagementGroups` | `int` | computed by management-groups.bicep |

### `modules/key-vault.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `key_vaults[].name` |
| `softDeleteRetentionDays` | `int` | `key_vaults[].soft_delete_retention_days` |
| `environmentClass` | `string` | `scenario.environment_class` |
| `allowedIpRanges` | `array` | `key_vaults[].allowed_ip_ranges` |
| `networkBypass` | `string` | setting of the template |
| `logAnalyticsWorkspaceId` | `string` | output of log-analytics.bicep |
| `principalId` | `string` | `azure.automation_identity.object_id` |
| `principalType` | `string` | setting of the template |
| `deploymentRoles` | `array` | setting of the template (the roles Microsoft Learn lists for the deploying identity) |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/log-analytics.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `workspaceName` | `string` | `operations.monitoring.log_analytics_workspace` |
| `retentionDays` | `int` | `operations.monitoring.retention_days` |
| `sku` | `string` | setting of the template (PerGB2018) |
| `actionGroupName` | `string` | `operations.monitoring.action_group` |
| `alertEmailAddresses` | `array` | `operations.notifications.emails`, `operations.monitoring.alert_email` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/management-groups.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `managementGroups` | `managementGroupType[]` | `landing_zone.management_groups[]` |
| `subscriptions` | `subscriptionType[]` | `landing_zone.subscriptions[]` |

### `modules/management-vm.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `management_vm.name` |
| `location` | `string` | `azure.location` |
| `vmSize` | `string` | `management_vm.size` |
| `adminUsername` | `string` | `management_vm.admin_username` |
| `adminPassword` | `string` (secure) | `management_vm.admin_password` |
| `subnetResourceId` | `string` | `management_vm.subnet_id` |
| `imageSku` | `string` | `management_vm.image_sku` |
| `osDiskType` | `string` | `management_vm.os_disk_type` |
| `tags` | `object` | `tags` |
| `enableEncryptionAtHost` | `bool` | none, a setting of the module |
| `zone` | `int` | none, a setting of the module |

### `modules/nat-gateway.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `landing_zone.connectivity.nat_gateway.name` |
| `publicIpName` | `string` | `landing_zone.connectivity.nat_gateway.public_ip_name` |
| `sku` | `string` | `landing_zone.connectivity.nat_gateway.sku` |
| `idleTimeoutMinutes` | `int` | `landing_zone.connectivity.nat_gateway.idle_timeout_minutes` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/network-security-groups.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `networkSecurityGroups` | `nsgType[]` | `landing_zone.network_security_groups[]` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/resource-groups.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `resourceGroups` | `resourceGroupType[]` | `landing_zone.resource_groups[]` |
| `subscriptionName` | `string` | `landing_zone.subscriptions[].name` (the entry this deployment targets) |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/role-assignments-subscription.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `principalId` | `string` | `azure.automation_identity.object_id` |
| `principalType` | `string` | setting of the template |
| `roles` | `array` | `devops.authentication.roles` |

### `modules/role-assignments.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `principalId` | `string` | `azure.automation_identity.object_id` |
| `principalType` | `string` | setting of the template |
| `roles` | `array` | `azure.automation_identity.resource_group_roles[].roles` |

### `modules/user-assigned-identity.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `azure.automation_identity.name` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/virtual-network.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `name` | `string` | `landing_zone.networks[].name` |
| `addressSpace` | `array` | `landing_zone.networks[].address_space` |
| `dnsServers` | `array` | `landing_zone.networks[].dns_servers` |
| `subnets` | `subnetType[]` | `landing_zone.networks[].subnets[]` |
| `networkSecurityGroupIds` | `object` | output of network-security-groups.bicep |
| `natGatewayId` | `string` | output of nat-gateway.bicep |
| `natGatewaySubnets` | `array` | `landing_zone.connectivity.nat_gateway.subnets` |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |

### `modules/vpn-gateway.bicep`

| Parameter | Type | infrastructure.yml key |
|---|---|---|
| `virtualNetworkName` | `string` | `landing_zone.connectivity.vpn_gateway.network` |
| `name` | `string` | `landing_zone.connectivity.vpn_gateway.name` |
| `sku` | `string` | `landing_zone.connectivity.vpn_gateway.sku` |
| `publicIpName` | `string` | `landing_zone.connectivity.vpn_gateway.public_ip_name` |
| `secondaryPublicIpName` | `string` | `landing_zone.connectivity.vpn_gateway.secondary_public_ip_name` |
| `activeActive` | `bool` | `landing_zone.connectivity.vpn_gateway.active_active` |
| `bgpAsn` | `int` | `landing_zone.connectivity.vpn_gateway.bgp_asn` |
| `localGatewayName` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].local_gateway_name` |
| `localGatewayIp` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_public_ip` |
| `localAddressPrefixes` | `array` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_address_prefixes` |
| `peerAsn` | `int` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_asn` |
| `peerBgpAddress` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].peer_bgp_address` |
| `connectionName` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].connection_name` |
| `routingWeight` | `int` | setting of the template |
| `sharedKey` | `string` | `landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key` (a secret reference: resolved at run time) |
| `p2sAddressPool` | `string` | `landing_zone.connectivity.vpn_gateway.point_to_site.address_pool` |
| `p2sAuthentication` | `string` | `landing_zone.connectivity.vpn_gateway.point_to_site.authentication` |
| `p2sProtocols` | `array` | `landing_zone.connectivity.vpn_gateway.point_to_site.protocols` |
| `p2sRootCertificateName` | `string` | `landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate_name` |
| `p2sRootCertificateData` | `string` | `landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate` (a secret reference: resolved at run time) |
| `azureVpnClientApplication` | `string` | setting of the template (the Azure VPN Client application) |
| `location` | `string` | `azure.location` |
| `tags` | `object` | `tags` |
