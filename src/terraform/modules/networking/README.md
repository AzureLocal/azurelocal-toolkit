# networking

Hub virtual network, subnets, NSGs and rules, NAT gateway, VPN gateway with its site-to-site connection, and Azure Bastion.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 04: task 01 (virtual network), task 02 (VPN gateway), task 03 (site-to-site connection), task 05 (Bastion), task 06 (network security groups), task 07 (NAT gateway). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment`.
- Point-to-site VPN (task 04) is not in this module: see the gaps in [docs/terraform.md](../../../../docs/terraform.md).

## Providers

azurerm `~> 4.0` and azapi `~> 2.12` (the Azure Verified Modules use AzAPI). Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `vnet_name` | `string` | yes | Name of the hub virtual network. |
| `vnet_address_space` | `list(string)` | yes | Address space for the hub VNet. |
| `location` | `string` | yes | Azure region. |
| `resource_group_name` | `string` | yes | Resource group of the hub virtual network, its subnets and NSGs. |
| `dns_servers` | `list(string)` | no | Custom DNS servers for the VNet. |
| `subnets` | `map(object({ name = string address_prefix = string }))` | yes | Map of subnet key to subnet configuration. |
| `nsgs` | `list(...)` | no | NSGs with rules (landing_zone.network_security_groups[]): one value in each address and port field of a rule. |
| `nsg_subnet_map` | `map(string)` | no | Map of subnet key to NSG name for association. |
| `enable_nat_gateway` | `bool` | no | Whether to deploy a NAT Gateway (landing_zone.connectivity.nat_gateway). |
| `nat_gateway_idle_timeout` | `number` | no | NAT Gateway idle timeout in minutes, 4 to 120 (landing_zone.connectivity.nat_gateway.idle_timeout_minutes). Not set: the Azure default of 4 minutes. |
| `nat_config` | `object(...)` | no | NAT gateway (landing_zone.connectivity.nat_gateway): name, the name of its public IP, SKU (Standard or StandardV2), resource group, network (the hub) and the hub subnets it serves. |
| `enable_vpn_gateway` | `bool` | no | Whether to deploy a VPN Gateway. |
| `vpn_config` | `object(...)` | no | VPN Gateway configuration (landing_zone.connectivity.vpn_gateway and its first site_to_site entry). |
| `vpn_shared_key` | `string` | no | Shared key for the VPN connection. Resolve from Key Vault at runtime. (sensitive) |
| `vpn_ip_configuration_name` | `string` | no | Name of the IP configuration of the VPN gateway (of the first instance in active-active mode). |
| `vpn_secondary_ip_configuration_name` | `string` | no | Name of the IP configuration of the second instance of an active-active VPN gateway. |
| `enable_bastion` | `bool` | no | Whether to deploy Azure Bastion. |
| `bastion_config` | `object(...)` | no | Bastion host configuration (landing_zone.connectivity.bastion). |
| `bastion_ip_configuration_name` | `string` | no | Name of the IP configuration of the Bastion host. |
| `tags` | `map(string)` | no | Tags to apply to all networking resources. |

## Outputs

| Name | Description |
|---|---|
| `vnet_id` | ID of the hub virtual network. |
| `vnet_name` | Name of the hub virtual network. |
| `subnet_ids` | Map of subnet key to subnet ID. |
| `nsg_ids` | Map of NSG name to NSG ID. |
| `vpn_gateway_id` | VPN Gateway ID (empty if not deployed). |
| `vpn_gateway_public_ip` | VPN Gateway public IPs, comma separated (empty if not deployed). |
| `bastion_public_ip` | Bastion host public IP (empty if not deployed). |
| `nat_gateway_id` | NAT Gateway ID (empty if not deployed). |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "networking" {
  source = "../../modules/networking"

  vnet_name           = "vnet-hub-001"
  vnet_address_space  = ["198.51.100.0/24"]
  location            = "eastus"
  resource_group_name = "rg-hub-001"
  subnets = {
    management = { name = "snet-management", address_prefix = "198.51.100.0/26" }
    gateway    = { name = "GatewaySubnet", address_prefix = "198.51.100.192/27" }
  }
  enable_vpn_gateway = false
}
```

## Notes

The subnet keys `gateway` and `bastion` are the ones the VPN gateway and Bastion use. The shared key of the VPN connection is a secret: supply it with `TF_VAR_vpn_shared_key`.
