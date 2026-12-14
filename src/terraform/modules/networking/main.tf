# =============================================================================
# Networking Module — VNet, Subnets, NSGs, VPN, Bastion, NAT Gateway
# =============================================================================
# Mirrors: Implementation Part 2, Phase 4 (Stage 06) — Networking components
# Built from Microsoft's standard and Azure Verified Modules (AVM):
#   Microsoft Learn: Tutorial: Create a site-to-site VPN connection in the Azure portal (virtual network, VPN gateway, local network gateway, connection)
#     https://learn.microsoft.com/azure/vpn-gateway/tutorial-site-to-site-portal
# Every name, SKU, resource group and setting comes from landing_zone.networks[role=hub],
# landing_zone.network_security_groups[] and landing_zone.connectivity of infrastructure.yml.
#
# Azure Verified Modules (AVM) used here, each pinned to an exact version (a module below 1.0.0 may change in a minor release,
# AVM SNFR17), with enable_telemetry = false:
#   - Virtual network and subnets: Azure/avm-res-network-virtualnetwork/azurerm 0.23.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-virtualnetwork/azurerm/0.23.0
#   - Network security groups and rules: Azure/avm-res-network-networksecuritygroup/azurerm 0.7.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-networksecuritygroup/azurerm/0.7.0
#   - NAT gateway and its public IP: Azure/avm-res-network-natgateway/azurerm 0.4.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-natgateway/azurerm/0.4.0
#   - Bastion host: Azure/avm-res-network-bastionhost/azurerm 0.10.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-bastionhost/azurerm/0.10.0
#   - Public IPs of the VPN gateway and the Bastion host: Azure/avm-res-network-publicipaddress/azurerm 0.3.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-publicipaddress/azurerm/0.3.0
#   - Local network gateway (the on-premises site): Azure/avm-res-network-localnetworkgateway/azurerm 0.3.0 (Available)
#       https://registry.terraform.io/modules/Azure/avm-res-network-localnetworkgateway/azurerm/0.3.0
# Our own azurerm resources, and why:
#   - VPN gateway and the site-to-site connection: the AVM module for a virtual network gateway
#     (Azure/avm-res-network-virtualnetworkgateway, https://registry.terraform.io/modules/Azure/avm-res-network-virtualnetworkgateway/azurerm) is
#     Proposed in the AVM index and has no registry release for azurerm; the older pattern Azure/avm-ptn-vnetgateway/azurerm is Deprecated.
#     The connection has no AVM resource module for azurerm either. Recheck each release: when the gateway module is Available, replace
#     azurerm_virtual_network_gateway and azurerm_virtual_network_gateway_connection and move the state.
#   - The Bastion public IP is created here (with the AVM public IP module) and passed in, because the Bastion AVM module does not output
#     the address it creates and the module outputs bastion_public_ip. (The NAT gateway's public IP is created by the NAT module.)
# =============================================================================

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # The Azure Verified Modules below use AzAPI.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  # The Azure Verified Modules take a resource group as an ID (parent_id); this module takes names.
  subscription_prefix = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/"
  hub_rg_id           = "${local.subscription_prefix}${var.resource_group_name}"
}

# -----------------------------------------------------------------------------
# Network Security Groups (and their rules). Created before the virtual network: the subnets name them.
# -----------------------------------------------------------------------------
module "nsg" {
  source  = "Azure/avm-res-network-networksecuritygroup/azurerm"
  version = "0.7.0"

  for_each = { for nsg in var.nsgs : nsg.name => nsg }

  name      = each.value.name
  location  = var.location
  parent_id = local.hub_rg_id
  security_rules = {
    for rule in each.value.rules : rule.name => {
      name                       = rule.name
      priority                   = rule.priority
      direction                  = rule.direction
      access                     = rule.access
      protocol                   = rule.protocol
      source_port_range          = rule.source_port_range
      destination_port_range     = rule.destination_port_range
      source_address_prefix      = rule.source_address_prefix
      destination_address_prefix = rule.destination_address_prefix
    }
  }
  tags             = var.tags
  enable_telemetry = false
}

# -----------------------------------------------------------------------------
# NAT Gateway (landing_zone.connectivity.nat_gateway). Its public IP has the SKU of the
# gateway: a StandardV2 NAT gateway takes StandardV2 public IPs only, a Standard one
# Standard public IPs only (Microsoft Learn: Azure NAT Gateway SKUs,
# https://learn.microsoft.com/azure/nat-gateway/nat-sku). A Standard public IP is static
# (Microsoft Learn: Public IP addresses, SKU). The module creates the public IP and attaches it.
# -----------------------------------------------------------------------------
locals {
  # The key of a subnet in var.subnets by its name (the gateway and Bastion subnets have the keys gateway and bastion).
  subnet_key_by_name = { for k, s in var.subnets : s.name => k }
  nat_sku            = coalesce(var.nat_config.sku, "Standard")
}

resource "terraform_data" "nat_checks" {
  count = var.enable_nat_gateway ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.nat_config.name != "" && var.nat_config.public_ip_name != ""
      error_message = "landing_zone.connectivity.nat_gateway needs name and public_ip_name."
    }
    precondition {
      condition     = var.nat_config.network == "" || var.nat_config.network == var.vnet_name
      error_message = "landing_zone.connectivity.nat_gateway.network must be the hub network this module creates."
    }
    precondition {
      condition     = alltrue([for s in var.nat_config.subnets : contains(keys(local.subnet_key_by_name), s)])
      error_message = "Every subnet of landing_zone.connectivity.nat_gateway.subnets must be a subnet of the hub network."
    }
  }
}

module "nat_gateway" {
  source  = "Azure/avm-res-network-natgateway/azurerm"
  version = "0.4.0"

  for_each = var.enable_nat_gateway ? { main = var.nat_config } : {}

  name                    = each.value.name
  location                = var.location
  parent_id               = "${local.subscription_prefix}${each.value.resource_group}"
  sku_name                = local.nat_sku
  idle_timeout_in_minutes = coalesce(var.nat_gateway_idle_timeout, 4)
  public_ips = {
    main = { name = each.value.public_ip_name }
  }
  public_ip_configuration = {
    main = {
      allocation_method = "Static"
      sku               = local.nat_sku
      # azurerm_public_ip set no zones; the module's default is all three zones, which a region without zones refuses.
      zones = []
    }
  }
  tags             = var.tags
  enable_telemetry = false

  depends_on = [terraform_data.nat_checks]
}

# -----------------------------------------------------------------------------
# Virtual Network (Hub) and Subnets. A subnet takes its NSG (var.nsg_subnet_map) and the NAT gateway (nat_config.subnets) in its definition.
# -----------------------------------------------------------------------------
module "hub" {
  source  = "Azure/avm-res-network-virtualnetwork/azurerm"
  version = "0.23.0"

  name          = var.vnet_name
  location      = var.location
  parent_id     = local.hub_rg_id
  address_space = toset(var.vnet_address_space)
  dns_servers   = length(var.dns_servers) > 0 ? { dns_servers = var.dns_servers } : null
  subnets = {
    for key, s in var.subnets : key => {
      name           = s.name
      address_prefix = s.address_prefix
      # azurerm_subnet allowed default outbound access; the module's default switches it off.
      default_outbound_access_enabled = true
      # A subnet whose NSG is not in var.nsgs gets no association: that NSG is made elsewhere (the PowerShell scripts, for example).
      network_security_group = (contains(keys(var.nsg_subnet_map), key) && contains([for nsg in var.nsgs : nsg.name], var.nsg_subnet_map[key])
      ? { id = module.nsg[var.nsg_subnet_map[key]].resource_id } : null)
      nat_gateway = (var.enable_nat_gateway && contains(var.nat_config.subnets, s.name)
      ? { id = module.nat_gateway["main"].resource_id } : null)
    }
  }
  tags             = var.tags
  enable_telemetry = false
}

# -----------------------------------------------------------------------------
# VPN Gateway (landing_zone.connectivity.vpn_gateway). A VPN gateway takes Standard SKU
# public IPs assigned as Static, two of them in active-active mode (Microsoft Learn: About
# active-active mode VPN gateways, https://learn.microsoft.com/azure/vpn-gateway/about-active-active-gateways).
# -----------------------------------------------------------------------------
locals {
  vpn_public_ip_names = var.vpn_config.active_active == true ? [var.vpn_config.public_ip_name, var.vpn_config.secondary_public_ip_name] : [var.vpn_config.public_ip_name]
}

resource "terraform_data" "vpn_checks" {
  count = var.enable_vpn_gateway ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.vpn_config.public_ip_name != "" && (!var.vpn_config.active_active || var.vpn_config.secondary_public_ip_name != "")
      error_message = "landing_zone.connectivity.vpn_gateway needs public_ip_name, and secondary_public_ip_name when active_active is true."
    }
    precondition {
      condition     = var.vpn_config.network == "" || var.vpn_config.network == var.vnet_name
      error_message = "landing_zone.connectivity.vpn_gateway.network must be the hub network this module creates."
    }
  }
}

module "vpn_public_ip" {
  source  = "Azure/avm-res-network-publicipaddress/azurerm"
  version = "0.3.0"

  count = var.enable_vpn_gateway ? length(local.vpn_public_ip_names) : 0

  name              = local.vpn_public_ip_names[count.index]
  location          = var.location
  parent_id         = "${local.subscription_prefix}${var.vpn_config.resource_group}"
  allocation_method = "Static"
  sku               = "Standard"
  # azurerm_public_ip set no zones; the module's default is all three zones, which a region without zones refuses.
  zones            = []
  tags             = var.tags
  enable_telemetry = false

  depends_on = [terraform_data.vpn_checks]
}

# The generation follows the SKU (Microsoft Learn: VPN Gateway SKUs): VpnGw1AZ is Generation1, VpnGw2AZ and above are Generation2.
resource "azurerm_virtual_network_gateway" "vpn" {
  count = var.enable_vpn_gateway ? 1 : 0

  name                = var.vpn_config.gateway_name
  location            = var.location
  resource_group_name = var.vpn_config.resource_group
  # A VPN gateway (not ExpressRoute), route based: active-active and BGP need a route-based VPN (Microsoft Learn: About active-active mode VPN gateways).
  type          = "Vpn"
  vpn_type      = "RouteBased"
  sku           = var.vpn_config.sku
  generation    = var.vpn_config.sku == "VpnGw1AZ" ? "Generation1" : "Generation2"
  active_active = var.vpn_config.active_active
  enable_bgp    = var.vpn_config.bgp_enabled

  dynamic "ip_configuration" {
    for_each = module.vpn_public_ip
    content {
      name                 = ip_configuration.key == 0 ? var.vpn_ip_configuration_name : var.vpn_secondary_ip_configuration_name
      public_ip_address_id = ip_configuration.value.resource_id
      # Azure assigns the gateway's private address in GatewaySubnet itself.
      private_ip_address_allocation = "Dynamic"
      subnet_id                     = module.hub.subnets["gateway"].resource_id
    }
  }

  dynamic "bgp_settings" {
    for_each = var.vpn_config.bgp_enabled ? [1] : []
    content {
      asn = var.vpn_config.bgp_asn
    }
  }

  tags = var.tags
}

# Local Network Gateway (on-premises site): the Azure Verified Module (Azure/avm-res-network-localnetworkgateway/azurerm 0.3.0).
module "local_network_gateway" {
  source  = "Azure/avm-res-network-localnetworkgateway/azurerm"
  version = "0.3.0"

  count = var.enable_vpn_gateway ? 1 : 0

  name                = var.vpn_config.local_gateway_name
  location            = var.location
  resource_group_name = var.vpn_config.resource_group
  gateway_address     = var.vpn_config.local_gateway_ip
  address_space       = var.vpn_config.local_address_prefixes
  bgp_settings = var.vpn_config.bgp_enabled && var.vpn_config.peer_asn != null ? {
    asn                 = var.vpn_config.peer_asn
    bgp_peering_address = var.vpn_config.peer_bgp_address
  } : null
  tags             = var.tags
  enable_telemetry = false
}

# Site-to-Site VPN Connection. IPsec is the connection type of a site-to-site VPN (the other types are VNet-to-VNet and ExpressRoute).
resource "azurerm_virtual_network_gateway_connection" "s2s" {
  count = var.enable_vpn_gateway ? 1 : 0

  name                       = var.vpn_config.connection_name
  location                   = var.location
  resource_group_name        = var.vpn_config.resource_group
  type                       = "IPsec"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.vpn[0].id
  local_network_gateway_id   = module.local_network_gateway[0].resource_id
  shared_key                 = var.vpn_shared_key
  enable_bgp                 = var.vpn_config.bgp_enabled
  routing_weight             = var.vpn_config.routing_weight
  tags                       = var.tags
}

# -----------------------------------------------------------------------------
# Azure Bastion (landing_zone.connectivity.bastion): the Azure Verified Module below
# (Azure/avm-res-network-bastionhost/azurerm 0.10.0). Its public IP must be Standard SKU and
# Static (Microsoft Learn: About Azure Bastion configuration settings, Public IP address,
# https://learn.microsoft.com/azure/bastion/configuration-settings#public-ip-address).
# -----------------------------------------------------------------------------
resource "terraform_data" "bastion_checks" {
  count = var.enable_bastion ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.bastion_config.public_ip_name != ""
      error_message = "landing_zone.connectivity.bastion needs public_ip_name."
    }
    precondition {
      condition     = var.bastion_config.network == "" || var.bastion_config.network == var.vnet_name
      error_message = "landing_zone.connectivity.bastion.network must be the hub network this module creates."
    }
  }
}

module "bastion_public_ip" {
  source  = "Azure/avm-res-network-publicipaddress/azurerm"
  version = "0.3.0"

  count = var.enable_bastion ? 1 : 0

  name              = var.bastion_config.public_ip_name
  location          = var.location
  parent_id         = "${local.subscription_prefix}${var.bastion_config.resource_group}"
  allocation_method = "Static"
  sku               = "Standard"
  # azurerm_public_ip set no zones; the module's default is all three zones, which a region without zones refuses.
  zones            = []
  tags             = var.tags
  enable_telemetry = false

  depends_on = [terraform_data.bastion_checks]
}

module "bastion" {
  source  = "Azure/avm-res-network-bastionhost/azurerm"
  version = "0.10.0"

  for_each = var.enable_bastion ? { main = var.bastion_config } : {}

  name      = each.value.name
  location  = var.location
  parent_id = "${local.subscription_prefix}${each.value.resource_group}"
  sku       = coalesce(each.value.sku, "Basic")
  ip_configuration = {
    name                 = var.bastion_ip_configuration_name
    subnet_id            = module.hub.subnets["bastion"].resource_id
    create_public_ip     = false
    public_ip_address_id = module.bastion_public_ip[0].resource_id
  }
  tags             = var.tags
  enable_telemetry = false
}
