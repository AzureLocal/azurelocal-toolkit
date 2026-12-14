# =============================================================================
# Azure Local cluster, logical networks, and Marketplace gallery images
#
# Built from Microsoft's standards:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   Microsoft Learn: Create logical networks for Azure Local VMs enabled by Azure Arc
#     https://learn.microsoft.com/azure/azure-local/manage/create-logical-networks
#   Microsoft Learn: Create Azure Local VM image using Azure Marketplace images
#     https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-image-azure-marketplace
# Azure Verified Modules (AVM):
#   Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2
#     https://registry.terraform.io/modules/Azure/avm-res-azurestackhci-cluster/azurerm/2.0.2
#     Status: Available; recheck each release.
#   Azure/avm-res-azurestackhci-logicalnetwork/azurerm 2.0.0
#     https://registry.terraform.io/modules/Azure/avm-res-azurestackhci-logicalnetwork/azurerm/2.0.0
#     Status: Available; recheck each release.
#
# avm-res-azurestackhci-virtualmachineinstance 2.1.1 exists and is Available,
# but is not used: infrastructure.yml has no Azure Local VM instance key, so
# no instance values may be invented. Marketplace images use the azurerm
# resource because the AVM index has no Terraform module for them; recheck
# the index each release.
# =============================================================================

data "azurerm_resource_group" "this" {
  name = var.resource_group_name
}

data "azurerm_key_vault" "deployment_user_password" {
  name                = var.deployment_user_password_key_vault_name
  resource_group_name = var.credentials_key_vault_resource_group_name
}

data "azurerm_key_vault_secret" "deployment_user_password" {
  name         = var.deployment_user_password_secret_name
  key_vault_id = data.azurerm_key_vault.deployment_user_password.id
}

data "azurerm_key_vault" "local_admin_password" {
  name                = var.local_admin_password_key_vault_name
  resource_group_name = var.credentials_key_vault_resource_group_name
}

data "azurerm_key_vault_secret" "local_admin_password" {
  name         = var.local_admin_password_secret_name
  key_vault_id = data.azurerm_key_vault.local_admin_password.id
}

locals {
  management_intent   = one([for intent in var.network_intents : intent if contains(intent.trafficType, "Management")])
  storage_only_intent = try(one([for intent in var.network_intents : intent if contains(intent.trafficType, "Storage") && !contains(intent.trafficType, "Management") && !contains(intent.trafficType, "Compute")]), null)

  management_adapters = local.management_intent.adapter
  storage_adapters    = [for network in var.storage_networks : network.networkAdapterName]

  configuration_modes = {
    express      = "Express"
    infra_only   = "InfraOnly"
    keep_storage = "KeepStorage"
  }

  enabled_logical_networks = {
    for network in var.logical_networks : network.name => network
    if network.enabled != false
  }
}

module "cluster" {
  source  = "Azure/avm-res-azurestackhci-cluster/azurerm"
  version = "2.0.2"

  name                 = var.cluster_name
  location             = var.location
  resource_group_id    = data.azurerm_resource_group.this.id
  site_id              = var.naming_prefix
  naming_prefix        = var.naming_prefix
  custom_location_name = var.custom_location_name

  servers          = var.servers
  domain_fqdn      = var.domain_fqdn
  adou_path        = var.adou_path
  dns_servers      = var.dns_servers
  default_gateway  = var.default_gateway
  subnet_mask      = var.subnet_mask
  starting_address = var.starting_address
  ending_address   = var.ending_address

  intent_name          = local.management_intent.name
  traffic_type         = local.management_intent.trafficType
  compute_intent_name  = local.management_intent.name
  compute_traffic_type = local.management_intent.trafficType
  management_adapters  = local.management_adapters
  storage_intent_name  = try(local.storage_only_intent.name, local.management_intent.name)
  storage_traffic_type = try(local.storage_only_intent.trafficType, local.management_intent.trafficType)
  storage_networks = [
    for network in var.storage_networks : {
      name               = network.name
      networkAdapterName = network.networkAdapterName
      vlanId             = tostring(network.vlanId)
    }
  ]
  storage_connectivity_switchless = var.storage_connectivity_switchless
  configuration_mode              = local.configuration_modes[var.storage_configuration_mode]

  create_key_vault             = var.create_key_vault
  random_suffix                = false
  keyvault_name                = var.keyvault_name
  witness_storage_account_name = var.witness_storage_account_name

  rp_service_principal_object_id = var.hci_resource_provider_object_id
  tenant_id                      = var.tenant_id
  cluster_tags                   = var.tags
  enable_telemetry               = false

  deployment_user          = var.deployment_user
  deployment_user_password = data.azurerm_key_vault_secret.deployment_user_password.value
  local_admin_user         = var.local_admin_user
  local_admin_password     = data.azurerm_key_vault_secret.local_admin_password.value

  # For Azure Local 2503 and later, the ARM deployment guidance no longer
  # creates an ARB service principal or client secret. That step applies only
  # to 2411.3 and earlier. These required module inputs supply no credentials.
  service_principal_id     = ""
  service_principal_secret = ""
}

module "logical_network" {
  for_each = local.enabled_logical_networks

  source  = "Azure/avm-res-azurestackhci-logicalnetwork/azurerm"
  version = "2.0.0"

  custom_location_id   = module.cluster.customlocation.id
  location             = var.location
  name                 = each.value.name
  resource_group_id    = data.azurerm_resource_group.this.id
  vm_switch_name       = each.value.vm_switch_name
  ip_allocation_method = coalesce(each.value.ip_allocation_method, "Static")
  vlan_id              = each.value.vlan_id == null ? null : tostring(each.value.vlan_id)
  address_prefix       = each.value.address_prefix
  default_gateway      = each.value.gateway
  dns_servers          = each.value.dns_servers == null ? [] : each.value.dns_servers
  starting_address     = try(each.value.ip_pool.start, null)
  ending_address       = try(each.value.ip_pool.end, null)
  logical_network_tags = var.tags
  enable_telemetry     = false
}

resource "azurerm_stack_hci_marketplace_gallery_image" "this" {
  for_each = { for image in var.vm_images : image.name => image }

  name                = each.value.name
  resource_group_name = var.resource_group_name
  location            = var.location
  custom_location_id  = module.cluster.customlocation.id
  hyperv_generation   = var.image_hyperv_generation
  os_type             = each.value.os_type
  version             = each.value.version
  storage_path_id     = each.value.storage_path == null || each.value.storage_path == "" ? null : "${data.azurerm_resource_group.this.id}/providers/Microsoft.AzureStackHCI/storageContainers/${each.value.storage_path}"
  tags                = var.tags

  identifier {
    offer     = each.value.offer
    publisher = each.value.publisher
    sku       = each.value.sku
  }
}
