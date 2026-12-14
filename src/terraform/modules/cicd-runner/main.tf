# =============================================================================
# cicd-runner module - resource group, identity, network, NSG, role assignments
# =============================================================================
# Self-hosted CI/CD runners on Azure VMs (or a VM scale set), Linux or Windows,
# for GitHub Actions, GitLab CI/CD or Azure Pipelines. See compute.tf for the
# machines and templates/ for what runs at first boot. Every name and setting
# comes from devops.runners[], devops.runner_network and devops.runner_access of
# infrastructure.yml; a variable with a default is a setting of this code.
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy to Azure infrastructure with GitHub Actions (Terraform deployment with OpenID Connect sign-in)
#     https://learn.microsoft.com/devops/deliver/iac-github-actions
#   Microsoft Learn: Delegate Azure role assignment management to others with conditions (the role assignment condition below)
#     https://learn.microsoft.com/azure/role-based-access-control/delegate-role-assignments-portal
#
# Azure Verified Modules (AVM): NOT used yet. AVM Terraform modules exist for each part (Azure/avm-res-compute-virtualmachine/azurerm,
# avm-res-compute-virtualmachinescaleset, avm-res-network-virtualnetwork, avm-res-network-networksecuritygroup,
# avm-res-managedidentity-userassignedidentity, avm-res-authorization-roleassignment; the last four are used in modules/networking and
# modules/identity). The swap is not clean, and is left on purpose. What blocks it:
#   1. State: a deployed runner has azurerm_* addresses in its state. The AVM modules create azapi resources, and Terraform cannot move state
#      between provider types, so the identity, the NSG, the VNet and the VMs would be destroyed and created again. A new identity has a new
#      principal ID: every role assignment and the identity of each runner VM change with it.
#   2. Providers: the modules need an azapi provider (and an aliased one for the hub subscription); the module declares only azurerm
#      (with the alias azurerm.hub) and random, and the root passes only those.
#   3. Optional resources: the module can use an existing resource group (a data source), an existing VNet in another resource group, and an
#      existing subnet (it may still associate its NSG with it), and it creates the hub side of the peering in the hub subscription. The AVM
#      virtual network module owns its subnets and peerings and has no input for a subnet or peering on a VNet it does not own.
#   4. The Windows bootstrap runs as azurerm_virtual_machine_run_command with a generated administrator password in Key Vault, data disks
#      attach after the VM exists, and Linux can be a scale set: each needs its own check against the inputs of the VM and scale set modules.
#   5. tests/runner.tftest.hcl mocks azurerm and asserts azurerm resource attributes; it would be rewritten against azapi mocks.
# Recheck each release. Do the swap together with a state migration plan (new runners first, then retire the old ones).
# =============================================================================

locals {
  platform   = var.platform == "azdo" ? "azure_devops" : var.platform
  is_windows = var.os_type == "windows"
  is_ztp     = var.purpose == "ztp"
  use_vm     = var.compute_type == "vm"
  use_vmss   = var.compute_type == "vmss"

  default_labels = concat(
    var.base_labels,
    [var.os_type],
    local.is_windows ? [] : var.linux_labels,
    local.is_ztp ? var.ztp_labels : [],
  )
  labels = distinct(concat(local.default_labels, var.extra_labels))

  create_vnet   = var.existing_subnet_id == null && var.existing_vnet == null
  create_subnet = var.existing_subnet_id == null

  vnet_name           = local.create_vnet ? var.vnet_name : try(var.existing_vnet.name, null)
  vnet_resource_group = local.create_vnet ? local.resource_group_name : try(var.existing_vnet.resource_group_name, null)

  # BMC networks are always reachable outbound (Redfish on 443) for the ztp purpose.
  outbound_cidrs = distinct(concat(var.reachable_cidrs, var.bmc_cidrs))

  instance_names = [for i in range(var.runner_count) : format(var.instance_name_format, var.name_prefix, i + 1)]
  instances = {
    for i, n in local.instance_names : n => {
      index         = i
      computer_name = format(var.computer_name_format, var.computer_name_prefix, i + 1)
    }
  }

  tags = merge(var.tags, var.module_tags)

  # ABAC condition that limits which roles the runner may assign (constrained delegation). The syntax is Microsoft's (Microsoft Learn:
  # Delegate Azure role assignment management to others with conditions, https://learn.microsoft.com/azure/role-based-access-control/delegate-role-assignments-portal).
  delegable_ids = join(", ", var.rbac_administrator_delegable_role_ids)
  rbac_condition = length(var.rbac_administrator_delegable_role_ids) == 0 ? null : join("", [
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR ",
    "(@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.delegable_ids}})) AND ",
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR ",
    "(@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.delegable_ids}}))",
  ])

  # The built-in roles a runner needs for the jobs it runs: Microsoft fixes their names (Microsoft Learn: Azure built-in roles).
  role_assignments = merge(
    { for i, s in var.contributor_scopes : "contributor-${i}" => {
      scope       = s, role = "Contributor", condition = null
      description = "CI/CD runner ${var.name_prefix}: deploys and configures resources in this scope."
    } },
    { for i, s in var.rbac_administrator_scopes : "rbac-admin-${i}" => {
      scope       = s, role = "Role Based Access Control Administrator", condition = local.rbac_condition
      description = "CI/CD runner ${var.name_prefix}: assigns the roles that the Azure Local deployment needs, in this scope only."
    } },
    { for i, s in var.arc_machine_scopes : "arc-machine-${i}" => {
      scope       = s, role = "Azure Connected Machine Resource Administrator", condition = null
      description = "CI/CD runner ${var.name_prefix}: Arc Run Command on the machines in this scope."
    } },
    { for i, s in distinct(concat([var.registration_secret.key_vault_id], var.key_vault_reader_ids)) : "key-vault-${i}" => {
      scope       = s, role = "Key Vault Secrets User", condition = null
      description = "CI/CD runner ${var.name_prefix}: reads its registration credential and lab secrets."
    } },
    { for k, v in var.additional_role_assignments : "extra-${k}" => {
      scope       = v.scope, role = v.role_definition_name, condition = null
      description = "CI/CD runner ${var.name_prefix}: ${k}."
    } },
  )
}

# -----------------------------------------------------------------------------
# Resource group
# -----------------------------------------------------------------------------
resource "azurerm_resource_group" "this" {
  count = var.create_resource_group ? 1 : 0

  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

data "azurerm_resource_group" "this" {
  count = var.create_resource_group ? 0 : 1

  name = var.resource_group_name
}

locals {
  resource_group_name = coalesce(one(azurerm_resource_group.this[*].name), one(data.azurerm_resource_group.this[*].name))
}

# -----------------------------------------------------------------------------
# Identity. The runner signs in to Azure as this identity. It also reads its
# registration credential from Key Vault with it.
# -----------------------------------------------------------------------------
resource "azurerm_user_assigned_identity" "this" {
  name                = var.managed_identity_name
  location            = var.location
  resource_group_name = local.resource_group_name
  tags                = local.tags

  # Every other resource depends on the identity, so the input checks live here.
  lifecycle {
    precondition {
      condition     = !local.is_windows || local.use_vm
      error_message = "Windows runners must use compute_type = \"vm\". The Windows bootstrap runs through Run Command, which VM scale sets do not support."
    }
    precondition {
      condition     = !local.is_ztp || (local.is_windows && local.use_vm)
      error_message = "purpose = \"ztp\" needs os_type = \"windows\" and compute_type = \"vm\": ZTP shares images over SMB with Windows commands and keeps its state on the runner's disk."
    }
    precondition {
      condition     = !local.is_ztp || length(var.bmc_cidrs) > 0
      error_message = "purpose = \"ztp\" needs bmc_cidrs: the NSG allows inbound TCP 445 from those ranges only."
    }
    precondition {
      condition     = local.is_windows || length(var.admin_ssh_public_key) > 0
      error_message = "A Linux runner needs admin_ssh_public_key."
    }
    precondition {
      condition     = !local.create_vnet || (var.vnet_name != "" && length(var.vnet_address_space) > 0)
      error_message = "vnet_name and vnet_address_space are needed when the module creates the VNet."
    }
    precondition {
      condition     = !local.create_subnet || (var.subnet_name != "" && var.subnet_address_prefix != "")
      error_message = "subnet_name and subnet_address_prefix are needed when the module creates the subnet."
    }
    precondition {
      condition     = local.use_vm || var.data_disk_size_gb == 0
      error_message = "data_disk_size_gb is supported for compute_type = \"vm\" only."
    }
    precondition {
      condition     = local.platform != "azure_devops" || var.azure_devops_pool != ""
      error_message = "azure_devops_pool is needed when platform is azure_devops (devops.runners[].pool in infrastructure.yml). There is no default pool."
    }
    precondition {
      condition     = !local.create_vnet || !var.hub_peering.enabled || (var.hub_peering.spoke_name != "" && (!var.hub_peering.create_hub_side || var.hub_peering.hub_name != ""))
      error_message = "hub_peering needs spoke_name, and hub_name when the hub side is created (devops.runner_network.hub_peering.spoke_name and hub_name)."
    }
    precondition {
      condition     = !local.create_vnet || !var.hub_peering.enabled || !var.hub_peering.use_remote_gateways || var.hub_peering.allow_gateway_transit
      error_message = "hub_peering.use_remote_gateways needs the hub to allow gateway transit (landing_zone.networks[].allow_gateway_transit of the hub network)."
    }
  }
}

resource "azurerm_role_assignment" "this" {
  for_each = local.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  # A user-assigned managed identity is a service principal in Entra ID.
  principal_type    = "ServicePrincipal"
  description       = each.value.description
  condition         = each.value.condition
  condition_version = each.value.condition == null ? null : "2.0"
  # The identity is new and may not have replicated in Entra ID yet; the principal type is known.
  skip_service_principal_aad_check = true
}

# -----------------------------------------------------------------------------
# Network
# -----------------------------------------------------------------------------
resource "azurerm_virtual_network" "this" {
  count = local.create_vnet ? 1 : 0

  name                = var.vnet_name
  location            = var.location
  resource_group_name = local.resource_group_name
  address_space       = var.vnet_address_space
  dns_servers         = length(var.dns_servers) > 0 ? var.dns_servers : null
  tags                = local.tags

  depends_on = [azurerm_user_assigned_identity.this]
}

resource "azurerm_subnet" "this" {
  count = local.create_subnet ? 1 : 0

  name                            = var.subnet_name
  resource_group_name             = local.vnet_resource_group
  virtual_network_name            = local.create_vnet ? azurerm_virtual_network.this[0].name : var.existing_vnet.name
  address_prefixes                = [var.subnet_address_prefix]
  default_outbound_access_enabled = var.default_outbound_access_enabled

  depends_on = [azurerm_user_assigned_identity.this]
}

locals {
  subnet_id = var.existing_subnet_id != null ? var.existing_subnet_id : azurerm_subnet.this[0].id
}

# Spoke side of the hub peering (the VNet this module creates).
resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  count = local.create_vnet && var.hub_peering.enabled ? 1 : 0

  name                         = var.hub_peering.spoke_name
  resource_group_name          = local.resource_group_name
  virtual_network_name         = azurerm_virtual_network.this[0].name
  remote_virtual_network_id    = var.hub_peering.hub_vnet_id
  allow_virtual_network_access = var.peering_allow_virtual_network_access
  allow_forwarded_traffic      = var.hub_peering.allow_forwarded_traffic
  use_remote_gateways          = var.hub_peering.use_remote_gateways

  # The hub must allow gateway transit before the spoke may use its gateway.
  depends_on = [azurerm_virtual_network_peering.hub_to_spoke]
}

# Hub side. The hub subscription's provider creates it, unless the network team owns it.
resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  provider = azurerm.hub
  count    = local.create_vnet && var.hub_peering.enabled && var.hub_peering.create_hub_side ? 1 : 0

  name = var.hub_peering.hub_name
  # The resource group and the name of the hub VNet are the 5th and 9th segments of its resource ID (/subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<name>).
  resource_group_name          = split("/", var.hub_peering.hub_vnet_id)[4]
  virtual_network_name         = split("/", var.hub_peering.hub_vnet_id)[8]
  remote_virtual_network_id    = azurerm_virtual_network.this[0].id
  allow_virtual_network_access = var.peering_allow_virtual_network_access
  allow_forwarded_traffic      = var.hub_peering.allow_forwarded_traffic
  allow_gateway_transit        = var.hub_peering.allow_gateway_transit
}

# -----------------------------------------------------------------------------
# NSG. Nothing inbound except, for the ztp purpose, TCP 445 from the BMC ranges
# and, when you list them, administration from admin_source_cidrs.
# Outbound: Azure, package and runner downloads (HTTPS, HTTP, as
# devops.runner_network allows them), the lab ranges.
# -----------------------------------------------------------------------------
resource "azurerm_network_security_group" "this" {
  name                = var.nsg_name
  location            = var.location
  resource_group_name = local.resource_group_name
  tags                = local.tags

  depends_on = [azurerm_user_assigned_identity.this]
}

locals {
  # The ports are fixed by the protocols: SSH 22 (Linux) and RDP 3389 (Windows) for administration, HTTPS 443, HTTP 80, SMB 445.
  admin_port = local.is_windows ? "3389" : "22"
  r          = var.nsg_rule_settings

  # Service tags and the Azure platform address are Microsoft's: Internet, AzureCloud, and 168.63.129.16 (DNS, the wireserver and health
  # probes; Microsoft Learn: What is IP address 168.63.129.16?, https://learn.microsoft.com/azure/virtual-network/what-is-ip-address-168-63-129-16).
  nsg_rules_list = concat(
    [
      { key = "deny_inbound_internet", direction = "Inbound", access = "Deny", protocol = "*", source_prefixes = ["Internet"], dest_prefixes = ["*"], ports = ["*"], description = "Nothing from the internet." },
      { key = "allow_outbound_azure_platform", direction = "Outbound", access = "Allow", protocol = "*", source_prefixes = ["*"], dest_prefixes = ["168.63.129.16"], ports = ["*"], description = "Azure DNS, wireserver and health probe address." },
      { key = "allow_outbound_https_azure_cloud", direction = "Outbound", access = "Allow", protocol = "Tcp", source_prefixes = ["*"], dest_prefixes = ["AzureCloud"], ports = ["443"], description = "ARM, Entra ID, Key Vault." },
      { key = "deny_outbound_other", direction = "Outbound", access = "Deny", protocol = "*", source_prefixes = ["*"], dest_prefixes = ["*"], ports = ["*"], description = "Everything not listed above." },
    ],
    !var.allow_internet_https ? [] : [
      { key = "allow_outbound_https_internet", direction = "Outbound", access = "Allow", protocol = "Tcp", source_prefixes = ["*"], dest_prefixes = ["Internet"], ports = ["443"], description = "GitHub, GitLab, Azure DevOps, package repositories and runner downloads." },
    ],
    !var.allow_internet_http ? [] : [
      { key = "allow_outbound_http_internet", direction = "Outbound", access = "Allow", protocol = "Tcp", source_prefixes = ["*"], dest_prefixes = ["Internet"], ports = ["80"], description = "Package mirrors (signed metadata)." },
    ],
    length(local.outbound_cidrs) == 0 ? [] : [
      { key = "allow_outbound_lab_tcp", direction = "Outbound", access = "Allow", protocol = "Tcp", source_prefixes = ["*"], dest_prefixes = local.outbound_cidrs, ports = var.reachable_tcp_ports, description = "The lab over the peering or tunnel." },
    ],
    length(local.outbound_cidrs) == 0 || !var.allow_icmp ? [] : [
      { key = "allow_outbound_lab_icmp", direction = "Outbound", access = "Allow", protocol = "Icmp", source_prefixes = ["*"], dest_prefixes = local.outbound_cidrs, ports = ["*"], description = "Reachability checks." },
    ],
    !local.is_ztp ? [] : [
      { key = "allow_inbound_bmc_smb", direction = "Inbound", access = "Allow", protocol = "Tcp", source_prefixes = var.bmc_cidrs, dest_prefixes = ["*"], ports = ["445"], description = "The BMC's SMB client reads and writes the virtual USB image on the runner." },
    ],
    length(var.admin_source_cidrs) == 0 ? [] : [
      { key = "allow_inbound_admin", direction = "Inbound", access = "Allow", protocol = "Tcp", source_prefixes = var.admin_source_cidrs, dest_prefixes = ["*"], ports = [local.admin_port], description = "Administration from the listed ranges." },
    ],
  )
  # The rule names and priorities are settings of this code (nsg_rule_settings).
  nsg_rules = { for rule in local.nsg_rules_list : local.r[rule.key].name => merge(rule, { priority = local.r[rule.key].priority }) }
}

resource "azurerm_network_security_rule" "this" {
  for_each = local.nsg_rules

  name                         = each.key
  priority                     = each.value.priority
  direction                    = each.value.direction
  access                       = each.value.access
  protocol                     = each.value.protocol
  source_port_range            = "*"
  source_address_prefix        = length(each.value.source_prefixes) == 1 ? each.value.source_prefixes[0] : null
  source_address_prefixes      = length(each.value.source_prefixes) > 1 ? each.value.source_prefixes : null
  destination_address_prefix   = length(each.value.dest_prefixes) == 1 ? each.value.dest_prefixes[0] : null
  destination_address_prefixes = length(each.value.dest_prefixes) > 1 ? each.value.dest_prefixes : null
  destination_port_range       = length(each.value.ports) == 1 ? each.value.ports[0] : null
  destination_port_ranges      = length(each.value.ports) > 1 ? each.value.ports : null
  description                  = each.value.description
  resource_group_name          = local.resource_group_name
  network_security_group_name  = azurerm_network_security_group.this.name
}

resource "azurerm_subnet_network_security_group_association" "this" {
  count = local.create_subnet || var.associate_nsg_with_existing_subnet ? 1 : 0

  subnet_id                 = local.subnet_id
  network_security_group_id = azurerm_network_security_group.this.id

  depends_on = [azurerm_network_security_rule.this]
}
