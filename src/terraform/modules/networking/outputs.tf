# =============================================================================
# Networking Module — Outputs
# =============================================================================

output "vnet_id" {
  description = "ID of the hub virtual network."
  value       = module.hub.resource_id
}

output "vnet_name" {
  description = "Name of the hub virtual network."
  value       = module.hub.name
}

output "subnet_ids" {
  description = "Map of subnet key to subnet ID."
  value       = { for k, s in module.hub.subnets : k => s.resource_id }
}

output "nsg_ids" {
  description = "Map of NSG name to NSG ID."
  value       = { for k, nsg in module.nsg : k => nsg.resource_id }
}

output "vpn_gateway_id" {
  description = "VPN Gateway ID (empty if not deployed)."
  value       = var.enable_vpn_gateway ? azurerm_virtual_network_gateway.vpn[0].id : ""
}

output "vpn_gateway_public_ip" {
  description = "VPN Gateway public IPs, comma separated (empty if not deployed)."
  value       = join(",", [for p in module.vpn_public_ip : coalesce(p.public_ip_address, "")])
}

output "bastion_public_ip" {
  description = "Bastion host public IP (empty if not deployed)."
  value       = var.enable_bastion ? coalesce(module.bastion_public_ip[0].public_ip_address, "") : ""
}

output "nat_gateway_id" {
  description = "NAT Gateway ID (empty if not deployed)."
  value       = var.enable_nat_gateway ? module.nat_gateway["main"].resource_id : ""
}
