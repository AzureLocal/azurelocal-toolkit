# =============================================================================
# Compute Module — Management VMs (DC, Jumpbox, WAC, Syslog)
# =============================================================================
# Mirrors: Implementation Part 2, Phase 4 (Stage 06) — Management VMs
# Provisions VM shells only. Guest OS config is handled by Ansible/PowerShell.
# Each VM takes its own keys of landing_zone.virtual_machines[]: resource group,
# size, address, administrator, image and disk.
#
# A VM in Azure is one call of the Azure Verified Module for virtual machines:
#   Module:  Azure/avm-res-compute-virtualmachine/azurerm
#   Version: 0.22.1 (pinned exactly: a module below 1.0.0 may change in a minor release, AVM SNFR17)
#   Status:  Available in the AVM Terraform resource module index
#   Source:  https://registry.terraform.io/modules/Azure/avm-res-compute-virtualmachine/azurerm/0.22.1
#            https://github.com/Azure/terraform-azurerm-avm-res-compute-virtualmachine
# The module creates the network interface of the VM; the module needs Terraform 1.16 or later and the AzAPI provider.
# =============================================================================

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # The Azure Verified Module below uses AzAPI.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.12"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  resource_group_prefix = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/"
  azure_vms             = { for k, v in var.management_vms : k => v if v.deployment_target == "azure" }
}

# -----------------------------------------------------------------------------
# NICs for the management VMs that are not deployed in Azure (deployment_target azurelocal or onprem): the address is reserved,
# no VM is created. A VM in Azure gets its NIC from the module below.
# -----------------------------------------------------------------------------
resource "azurerm_network_interface" "vm_nics" {
  for_each = { for k, v in var.management_vms : k => v if v.deployment_target != "azure" }

  name                = "${var.nic_name_prefix}${each.value.vm_name}"
  location            = var.location
  resource_group_name = each.value.resource_group

  ip_configuration {
    name      = var.ip_configuration_name
    subnet_id = each.value.subnet_id
    # landing_zone.virtual_machines[].private_ip is required: the address is set, never assigned by Azure.
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.private_ip
  }

  tags = var.tags
}

# -----------------------------------------------------------------------------
# Management Virtual Machines
# -----------------------------------------------------------------------------
module "vm" {
  source  = "Azure/avm-res-compute-virtualmachine/azurerm"
  version = "0.22.1"

  for_each = local.azure_vms

  name                = each.value.vm_name
  location            = var.location
  resource_group_name = each.value.resource_group
  parent_id           = "${local.resource_group_prefix}${each.value.resource_group}"
  os_type             = "Windows"
  sku_size            = each.value.vm_size
  # No availability zone: the deployment did not pick one (the module wants the choice made, null is none).
  zone = null

  account_credentials = {
    admin_credentials = {
      username                           = each.value.admin_username
      password                           = var.admin_password
      generate_admin_password_or_ssh_key = false
    }
    password_authentication_disabled = false
  }

  network_interfaces = {
    primary = {
      name = "${var.nic_name_prefix}${each.value.vm_name}"
      ip_configurations = {
        primary = {
          name = var.ip_configuration_name
          # landing_zone.virtual_machines[].private_ip is required: the address is set, never assigned by Azure.
          private_ip_address            = each.value.private_ip
          private_ip_address_allocation = "Static"
          private_ip_subnet_resource_id = each.value.subnet_id
        }
      }
    }
  }

  os_disk = {
    name                 = "${var.os_disk_name_prefix}${each.value.vm_name}"
    caching              = each.value.os_disk_caching
    storage_account_type = each.value.os_disk_type
    disk_size_gb         = each.value.os_disk_size_gb
  }

  # The Windows Server images: publisher MicrosoftWindowsServer, offer WindowsServer; the SKU follows landing_zone.virtual_machines[].os
  # (Microsoft Learn: Find and use Azure Marketplace VM images with Azure PowerShell).
  source_image_reference = {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = each.value.windows_server_sku
    version   = each.value.image_version
  }

  managed_identities = {
    system_assigned = strcontains(var.identity_type, "SystemAssigned")
  }

  boot_diagnostics = var.boot_diagnostics_enabled

  tags = merge(var.tags, {
    (var.role_tag_name) = each.value.role
  })

  enable_telemetry = false
}

# -----------------------------------------------------------------------------
# Store admin credentials in Key Vault: the secret each VM names in
# landing_zone.virtual_machines[].admin_password (keyvault://<vault>/<secret>).
# -----------------------------------------------------------------------------
resource "azurerm_key_vault_secret" "vm_admin_password" {
  # Keyed by the secret names of the file, which are known at plan time (the vault ID is not before the vault exists).
  for_each = toset([for v in var.management_vms : v.admin_password_secret_name if v.admin_password_secret_name != ""])

  name         = each.value
  value        = var.admin_password
  key_vault_id = var.key_vault_id

  content_type = var.secret_content_type
}
