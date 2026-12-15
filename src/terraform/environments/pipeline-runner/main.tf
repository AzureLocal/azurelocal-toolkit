locals {
  resource_group_name = var.create_resource_group ? module.resource_group[0].name : data.azurerm_resource_group.existing[0].name
  resource_group_id   = var.create_resource_group ? module.resource_group[0].resource_id : data.azurerm_resource_group.existing[0].id
  subnet_resource_id  = var.create_network ? module.virtual_network[0].subnets["runner"].resource_id : data.azapi_resource.existing_subnet[0].id

  federated_subjects = [
    for environment in var.github_environments :
    "repo:${var.github_repository}:environment:${environment}"
  ]

  role_assignment_requests = merge(
    {
      key_vault = {
        scope                = var.key_vault_id
        role_definition_name = "Key Vault Secrets User"
      }
    },
    {
      for index, assignment in var.role_assignments :
      "additional_${index}" => assignment
    }
  )

  runner_config_b64 = base64encode(jsonencode({
    admin_username           = var.admin_username
    federated_repository     = var.github_repository
    key_vault_id             = var.key_vault_id
    managed_identity_client  = module.identity.client_id
    registration_secret_name = var.registration_secret_name
    runner_labels            = var.runner_labels
    runner_sha256            = var.runner_sha256
    runner_version           = var.runner_version
    terraform_version        = var.terraform_version
    ansible_core_version     = var.ansible_core_version
    azure_collection_version = var.azure_collection_version
    az_module_version        = var.az_module_version
    powershell_yaml_version  = var.powershell_yaml_version
  }))
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-resources-resourcegroup/azurerm/0.2.1
module "resource_group" {
  count = var.create_resource_group ? 1 : 0

  source           = "Azure/avm-res-resources-resourcegroup/azurerm"
  version          = "0.2.1"
  enable_telemetry = false

  name     = var.resource_group_name
  location = var.location
  tags     = var.tags
}

# Microsoft Learn: https://learn.microsoft.com/azure/azure-resource-manager/management/manage-resource-groups-portal
data "azurerm_resource_group" "existing" {
  count = var.create_resource_group ? 0 : 1

  name = var.resource_group_name
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-managedidentity-userassignedidentity/azurerm/0.6.0
module "identity" {
  source           = "Azure/avm-res-managedidentity-userassignedidentity/azurerm"
  version          = "0.6.0"
  enable_telemetry = false

  name                = var.managed_identity_name
  location            = var.location
  resource_group_name = local.resource_group_name
  tags                = var.tags

  # One federated credential per GitHub environment. The AVM module creates them
  # (input federated_identity_credentials, verified in the module at version 0.6.0).
  # Microsoft Learn: https://learn.microsoft.com/entra/workload-id/workload-identity-federation
  federated_identity_credentials = {
    for environment in var.github_environments :
    "github-${environment}" => {
      name     = "github-${substr(sha256(environment), 0, 16)}"
      audience = [var.federated_audience]
      issuer   = var.federated_issuer
      subject  = "repo:${var.github_repository}:environment:${environment}"
    }
  }
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-network-networksecuritygroup/azurerm/0.7.0
module "network_security_group" {
  source           = "Azure/avm-res-network-networksecuritygroup/azurerm"
  version          = "0.7.0"
  enable_telemetry = false

  name      = "${var.name_prefix}-nsg"
  location  = var.location
  parent_id = local.resource_group_id
  tags      = var.tags

  security_rules = merge(
    {
      dns_platform_tcp = { name = "DnsPlatformTcp", priority = 110, direction = "Outbound", access = "Allow", protocol = "Tcp", source_port_range = "*", destination_port_range = "53", source_address_prefix = "*", destination_address_prefix = "AzurePlatformDNS" }
      dns_platform_udp = { name = "DnsPlatformUdp", priority = 111, direction = "Outbound", access = "Allow", protocol = "Udp", source_port_range = "*", destination_port_range = "53", source_address_prefix = "*", destination_address_prefix = "AzurePlatformDNS" }
      http_internet    = { name = "HttpInternet", priority = 210, direction = "Outbound", access = "Allow", protocol = "Tcp", source_port_range = "*", destination_port_range = "80", source_address_prefix = "*", destination_address_prefix = "Internet" }
    },
    {
      for index, service_tag in ["AzureActiveDirectory", "AzureCloud", "KeyVault", "Storage"] :
      "https_${lower(service_tag)}" => {
        name                       = "Https${service_tag}"
        priority                   = 100 + index
        direction                  = "Outbound"
        access                     = "Allow"
        protocol                   = "Tcp"
        source_port_range          = "*"
        destination_port_range     = "443"
        source_address_prefix      = "*"
        destination_address_prefix = service_tag
      }
    },
    {
      https_internet = {
        name                       = "HttpsInternet"
        priority                   = 200
        direction                  = "Outbound"
        access                     = "Allow"
        protocol                   = "Tcp"
        source_port_range          = "*"
        destination_port_range     = "443"
        source_address_prefix      = "*"
        destination_address_prefix = "Internet"
      }
      deny_other_outbound = {
        name                       = "DenyOtherOutbound"
        priority                   = 4096
        direction                  = "Outbound"
        access                     = "Deny"
        protocol                   = "*"
        source_port_range          = "*"
        destination_port_range     = "*"
        source_address_prefix      = "*"
        destination_address_prefix = "*"
      }
    },
    {
      for index, cidr in var.extra_outbound_cidrs :
      "extra_${index}" => {
        name                       = "ExtraHttps${index}"
        priority                   = 300 + index
        direction                  = "Outbound"
        access                     = "Allow"
        protocol                   = "Tcp"
        source_port_range          = "*"
        destination_port_range     = "443"
        source_address_prefix      = "*"
        destination_address_prefix = cidr
      }
    }
  )
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-network-virtualnetwork/azurerm/0.23.0
module "virtual_network" {
  count = var.create_network ? 1 : 0

  source           = "Azure/avm-res-network-virtualnetwork/azurerm"
  version          = "0.23.0"
  enable_telemetry = false

  name          = "${var.name_prefix}-vnet"
  location      = var.location
  parent_id     = local.resource_group_id
  address_space = toset(var.network_address_space)
  tags          = var.tags

  subnets = {
    runner = {
      name           = "${var.name_prefix}-subnet"
      address_prefix = var.subnet_address_prefixes[0]
      network_security_group = {
        id = module.network_security_group.resource_id
      }
    }
  }
}

# Microsoft Learn: https://learn.microsoft.com/azure/azure-resource-manager/management/manage-resources-portal
data "azapi_resource" "existing_subnet" {
  count = var.create_network ? 0 : 1

  type        = "Microsoft.Network/virtualNetworks/subnets@2024-05-01"
  resource_id = var.subnet_id
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-authorization-roleassignment/azurerm/0.3.2
module "role_assignment" {
  source           = "Azure/avm-res-authorization-roleassignment/azurerm"
  version          = "0.3.2"
  enable_telemetry = false

  role_assignments_azure_resource_manager = {
    for key, assignment in local.role_assignment_requests : key => {
      scope                = assignment.scope
      role_definition_name = assignment.role_definition_name
      principal_id         = module.identity.principal_id
      principal_type       = "ServicePrincipal"
    }
  }
}

# Registry: https://registry.terraform.io/modules/Azure/avm-res-compute-virtualmachine/azurerm/0.22.1
module "virtual_machine" {
  source           = "Azure/avm-res-compute-virtualmachine/azurerm"
  version          = "0.22.1"
  enable_telemetry = false

  name                = "${var.name_prefix}-vm"
  location            = var.location
  resource_group_name = local.resource_group_name
  os_type             = "Linux"
  sku_size            = var.vm_size
  # Null: this runner is zonal-agnostic; set a zone here to pin it (the AVM input is required).
  zone           = null
  admin_username = var.admin_username
  tags           = var.tags

  disable_password_authentication = true
  admin_ssh_keys = [{
    username   = var.admin_username
    public_key = var.admin_ssh_public_key
  }]

  source_image_reference = {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  os_disk = {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  managed_identities = {
    system_assigned            = false
    user_assigned_resource_ids = [module.identity.resource_id]
  }

  network_interfaces = {
    primary = {
      name    = "${var.name_prefix}-nic"
      primary = true
      ip_configurations = {
        primary = {
          name                          = "primary"
          primary                       = true
          private_ip_subnet_resource_id = local.subnet_resource_id
        }
      }
    }
  }

  custom_data = base64encode(templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    bootstrap_script_b64 = base64encode(file("${path.module}/../../../../scripts/common/pipeline-runner/Install-PipelineRunner.ps1"))
    runner_config_b64    = local.runner_config_b64
  }))

  depends_on = [module.role_assignment]
}

# Microsoft Learn: https://learn.microsoft.com/azure/virtual-network/virtual-network-network-interface
data "azurerm_network_interface" "runner" {
  name                = "${var.name_prefix}-nic"
  resource_group_name = local.resource_group_name

  depends_on = [module.virtual_machine]
}
