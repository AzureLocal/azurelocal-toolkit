# Bicep for the Azure foundation

The toolkit has Bicep templates for the Azure-side tasks of the Implementation guide, Part 2 (Azure foundation). They live in [`src/bicep`](../src/bicep/README.md) and are one of three routes to the same tasks: the PowerShell scripts (`scripts/deploy/02-azure-foundation`), the Terraform modules (`src/terraform`) and these templates. Use one route for each resource: do not deploy the same resource with two of them.

Every fact of an environment comes from a key of `infrastructure.yml` (defined in `config/variables/schema/master-registry.yaml`). A template has no name, address, SKU or subscription of its own; a parameter with a default is a setting of the template or an optional part. Secrets are never in a file.

Nothing in the repository deploys these templates: no script, no test and no pipeline runs `az deployment`. The commands below are for you to run, after you have read the template and the parameter file.

## Layout

| Path | What it is |
|---|---|
| `src/bicep/main.management-groups.bicep` | Scenario at tenant scope: management groups, new subscriptions, placement of subscriptions |
| `src/bicep/main.foundation.bicep` | Scenario at subscription scope: resource groups, budgets, role assignments, hub network, Arc gateway, Log Analytics, Key Vault |
| `src/bicep/main.azure-local.bicep` | Scenario at resource group scope (Bicep alternative to the quickstart ARM template): Azure Local instance, then logical networks and Marketplace images |
| `src/bicep/modules/` | One module for each part. A scenario calls them; you can also deploy one on its own |
| `src/bicep/parameters/` | Example parameter files (`.bicepparam`) with fictional Contoso names and the documentation ranges 192.0.2.0/24, 198.51.100.0/24 and 203.0.113.0/24 |
| `tests/bicep/Bicep.Tests.ps1` | Pester test: builds and lints every file, checks the parameter documentation and the registry keys |

The layout of the existing ARM material is unchanged: the documented Azure Local cluster deployment uses Microsoft's quickstart template (`main.azure-local.bicep` is a Bicep alternative that was not deployed against Azure), and the toolkit keeps only its parameter map and examples ([`config/azure/arm-templates`](../config/azure/arm-templates/README.md)). The copy of that template in `tests/fixtures/arm/microsoft-create-cluster` is a test fixture.

## Build

The Bicep CLI compiles offline and needs no sign-in. Install it with `az bicep install` (or from the Bicep releases) and run:

```powershell
# compile to ARM JSON on the screen; nothing is written and nothing contacts Azure
bicep build ./src/bicep/main.foundation.bicep --stdout > $null
bicep build ./src/bicep/main.management-groups.bicep --stdout > $null
bicep build-params ./src/bicep/parameters/foundation.example.bicepparam --stdout > $null
bicep lint ./src/bicep/main.foundation.bicep
```

`az bicep build --file <file> --stdout` is the same with the Azure CLI. Run the whole check with Pester:

```powershell
Import-Module Pester -RequiredVersion 5.9.1
Invoke-Pester ./tests/bicep/Bicep.Tests.ps1 -Output Detailed
```

or `./scripts/tools/qa/Test-BicepCode.ps1` (build and lint of every `.bicep` under `src`). Without the Bicep CLI the build tests are skipped with a message and the documentation tests still run.

## Deploy

Write your own parameter file from the example, with the values of your `infrastructure.yml`; keep it out of the repository. A secret comes from the environment of the session. Preview with `what-if` before you deploy (both talk to Azure: sign in to the tenant first).

```powershell
# 1. Management groups and subscription placement (tenant scope; the signed-in account needs the rights at the tenant root)
az deployment tenant what-if --location <region> `
    --template-file ./src/bicep/main.management-groups.bicep `
    --parameters <your>/management-groups.bicepparam
az deployment tenant create --location <region> --name azl-management-groups `
    --template-file ./src/bicep/main.management-groups.bicep `
    --parameters <your>/management-groups.bicepparam

# 2. Foundation of one subscription (subscription scope; select the subscription first)
az account set --subscription <subscription-id>
$env:AZL_VPN_SHARED_KEY = '<resolve landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key>'
az deployment sub what-if --location <region> `
    --template-file ./src/bicep/main.foundation.bicep `
    --parameters <your>/foundation.bicepparam
az deployment sub create --location <region> --name azl-foundation `
    --template-file ./src/bicep/main.foundation.bicep `
    --parameters <your>/foundation.bicepparam
```

Notes:

- The deployments are incremental (the default) and idempotent: a second run changes nothing that is already as the file says. They never delete anything.
- A VPN gateway takes 30 to 45 minutes and an Arc gateway about 10 minutes (up to 2 hours at times; Learn: Azure Arc gateway for Azure Local).
- Role assignments need the right to write role assignments (Owner, User Access Administrator or Role Based Access Control Administrator) on the scope.
- To deploy one module alone, deploy it at its scope, for example `az deployment group create --resource-group <group> --template-file ./src/bicep/modules/key-vault.bicep --parameters ...`; the scope of each module is the `targetScope` on its first lines.
- A subscription created by an alias in `main.management-groups.bicep` has no id until it exists: write the id into `landing_zone.subscriptions[].id` and deploy again to place it.
- Cost budgets of a resource group (`scope: resource_group`) are subscription budgets filtered to that resource group. The PowerShell script puts them at the resource group; the amount and alerts are the same.

## Which task each template covers

| Implementation guide task (Azure foundation) | Bicep | PowerShell script | Terraform |
|---|---|---|---|
| Phase 01, task 01: management groups | `modules/management-groups.bicep` (in `main.management-groups.bicep`) | `Deploy-ManagementGroups.ps1` | `modules/landing-zone` |
| Phase 01, task 02: subscriptions (new, and placement under a group) | `modules/management-groups.bicep` (aliases, placement) | `Deploy-Subscriptions.ps1`, `Invoke-SubscriptionMove-Orchestrated.ps1` | `modules/landing-zone` (placement only) |
| Phase 01, task 03: resource groups | `modules/resource-groups.bicep` | `Deploy-ResourceGroups.ps1` | `modules/landing-zone` |
| Phase 01, task 04: cost budgets | `modules/cost-budgets.bicep` | `Deploy-CostBudgets.ps1` | none |
| Phase 02, tasks 01 and 02: resource providers | Not possible in Bicep (registration is an action, not a resource) | `Register-ResourceProviders.ps1`, `Test-ResourceProviders.ps1` | none |
| Phase 03, task 01: deployment identity | `modules/user-assigned-identity.bicep` (managed identity only; a service principal is an Entra object) | `New-AutomationManagedIdentity.ps1`, `New-AzureLocalDeploymentServicePrincipal.ps1` | `modules/identity` |
| Phase 03, task 02: role assignments | `modules/role-assignments-subscription.bicep`, `modules/role-assignments.bicep`, the role assignments of `modules/key-vault.bicep` (Entra groups: not covered) | `Set-DeploymentRoleAssignments.ps1`, `Set-EntraGroupRoleAssignments.ps1` | `modules/identity` |
| Phase 04, task 01: virtual network | `modules/virtual-network.bicep` | `Deploy-VirtualNetworks.ps1` | `modules/networking` |
| Phase 04, task 02: VPN gateway | `modules/vpn-gateway.bicep` | `Deploy-VpnGateway.ps1` | `modules/networking` |
| Phase 04, task 03: site-to-site connection | `modules/vpn-gateway.bicep` (first `site_to_site` entry) | `New-VpnConnection.ps1` | `modules/networking` |
| Phase 04, task 04: point-to-site | `modules/vpn-gateway.bicep` | `Configure-P2sVpn.ps1` | none |
| Phase 04, task 05: Azure Bastion | `modules/bastion.bicep` | `New-AzureBastion.ps1` | `modules/networking` |
| Phase 04, task 06: network security groups | `modules/network-security-groups.bicep` (association through the subnets in `modules/virtual-network.bicep`) | `New-LandingZoneNsg.ps1` | `modules/networking` |
| Phase 04, task 07: NAT gateway | `modules/nat-gateway.bicep` | `New-NatGateway.ps1` | `modules/networking` |
| Phase 04, task 08: Arc gateway | `modules/arc-gateway.bicep` | `New-ArcGateway.ps1` | none |
| Phase 04, task 09: Log Analytics (and the action group) | `modules/log-analytics.bicep` | `Deploy-LogAnalyticsWorkspace.ps1`, `Deploy-ActionGroup.ps1` | `modules/monitoring` |
| Phase 04, task 10: Key Vault | `modules/key-vault.bicep` | `Deploy-KeyVaults.ps1` | `modules/identity` |
| Phase 04, task 11: management VMs | Not written | `Deploy-ManagementVMs.ps1` | `modules/compute` |
| Phase 05: PIM and Conditional Access | Not covered (Entra) | deferred scripts | none |
| Part 4: Azure Local cluster (ARM) | Microsoft's quickstart template is the documented route; `main.azure-local.bicep` (`modules/azure-local-cluster.bicep`) is a Bicep alternative, not deployed or validated against Azure | `Invoke-AzureLocalArmDeployment.ps1` | none |

## Parameter mapping

Each parameter takes its value from the key shown. The tables of the two scenario templates follow; the parameter of every module is in the [README of `src/bicep`](../src/bicep/README.md#parameter-mapping). The test fails when a `param` is missing from those tables, when a table names a `param` that does not exist, or when a key is not in the master registry.

An object parameter (`natGateway`, `vpnGateway`, `bastion`, `keyVaults`, `budgets`, `resourceGroups`, ...) takes the members of the key as camelCase properties: `landing_zone.connectivity.nat_gateway.public_ip_name` is `natGateway.publicIpName`. A resource group left out of a gateway (`resource_group` empty) is the resource group of the hub network.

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

## References

- [Bicep documentation](https://learn.microsoft.com/azure/azure-resource-manager/bicep/)
- [Deploy resources with Bicep and Azure CLI](https://learn.microsoft.com/azure/azure-resource-manager/bicep/deploy-cli)
- [Bicep parameters files](https://learn.microsoft.com/azure/azure-resource-manager/bicep/parameter-files)
- [Terraform for Azure Local](../src/terraform/README.md)
