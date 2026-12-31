# Exercise the root module with mocked providers; no Azure API calls are made.
# From the root folder: terraform init -backend=false && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test"
      name     = "rg-contoso-test"
      location = "eastus"
    }
  }

  mock_data "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.KeyVault/vaults/kv-contoso-test"
    }
  }

  mock_data "azurerm_key_vault_secret" {
    defaults = {
      id    = "https://kv-contoso-test.vault.azure.net/secrets/mock-secret/00000000000000000000000000000000"
      value = "mock-value"
    }
  }

  mock_data "azurerm_arc_machine" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.HybridCompute/machines/arc-contoso-test"
      identity = [{
        principal_id = "00000000-0000-0000-0000-000000000001"
        tenant_id    = "00000000-0000-0000-0000-000000000000"
        type         = "SystemAssigned"
      }]
    }
  }

  mock_resource "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.KeyVault/vaults/kv-contoso-test"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id                 = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.Storage/storageAccounts/stcontosowitness01"
      primary_access_key = "mock-value"
    }
  }

  mock_resource "azurerm_stack_hci_marketplace_gallery_image" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.AzureStackHCI/marketplaceGalleryImages/img-contoso-test"
    }
  }
}

mock_provider "azapi" {
  mock_data "azapi_resource_list" {
    defaults = {
      output = { value = [] }
    }
  }

  mock_data "azapi_resource" {
    defaults = {
      id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.ExtendedLocation/customLocations/cl-contoso-test"
      output = { value = [] }
    }
  }

  mock_resource "azapi_resource" {
    defaults = {
      id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.AzureStackHCI/clusters/hci-contoso"
      output = { value = [] }
    }
  }

  mock_resource "azapi_update_resource" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.AzureStackHCI/clusters/hci-contoso-test/deploymentSettings/default"
    }
  }
}

mock_provider "azuread" {}
mock_provider "modtm" {}
mock_provider "random" {}

variables {
  tenant_id       = "00000000-0000-0000-0000-000000000000"
  subscription_id = "00000000-0000-0000-0000-000000000000"
  location        = "eastus"

  resource_group_name = "rg-contoso-test"
  tags                = { environment = "test" }

  identity_model       = "active_directory"
  storage_architecture = "s2d"

  cluster_name                    = "hci-contoso"
  naming_prefix                   = "contoso"
  custom_location_name            = "cl-contoso-test"
  hci_resource_provider_object_id = "00000000-0000-0000-0000-000000000000"

  servers = [
    { name = "node-a", ipv4Address = "192.0.2.11" },
    { name = "node-b", ipv4Address = "192.0.2.12" },
  ]

  domain_fqdn      = "contoso.test"
  adou_path        = "OU=HCI,DC=contoso,DC=test"
  dns_servers      = ["192.0.2.53", "192.0.2.54"]
  default_gateway  = "192.0.2.1"
  subnet_mask      = "255.255.255.0"
  starting_address = "192.0.2.100"
  ending_address   = "192.0.2.150"

  network_intents = [
    {
      name        = "intent-a"
      trafficType = ["Management", "Compute"]
      adapter     = ["Port1", "Port2"]
    },
    {
      name        = "intent-b"
      trafficType = ["Storage"]
      adapter     = ["Port3", "Port4"]
    },
  ]

  storage_networks = [
    { name = "storage-a", networkAdapterName = "Port3", vlanId = 711 },
    { name = "storage-b", networkAdapterName = "Port4", vlanId = 712 },
  ]

  storage_connectivity_switchless = false
  storage_configuration_mode      = "express"
  witness_storage_account_name    = "stcontosowitness01"
  keyvault_name                   = "kv-contoso-test"
  create_key_vault                = true

  deployment_user                           = "contoso\\hci-deploy"
  local_admin_user                          = "hci-admin"
  credentials_key_vault_resource_group_name = "rg-contoso-test"
  deployment_user_password_key_vault_name   = "kv-contoso-test"
  deployment_user_password_secret_name      = "deployment-user"
  local_admin_password_key_vault_name       = "kv-contoso-test"
  local_admin_password_secret_name          = "local-admin"

  logical_networks = [
    {
      name                 = "ln-enabled"
      enabled              = true
      ip_allocation_method = "Static"
      vlan_id              = 101
      address_prefix       = "198.51.100.0/24"
      gateway              = "198.51.100.1"
      dns_servers          = ["198.51.100.53"]
      ip_pool              = { start = "198.51.100.100", end = "198.51.100.110" }
      vm_switch_name       = "ConvergedSwitch(intent-a)"
    },
    {
      name           = "ln-disabled"
      enabled        = false
      vm_switch_name = "ConvergedSwitch(intent-a)"
    },
  ]

  vm_images = [
    {
      name      = "img-contoso-test"
      publisher = "Contoso"
      offer     = "test-os"
      sku       = "test-sku"
      version   = "1.0.0"
      os_type   = "Windows"
    },
  ]

  image_hyperv_generation = "V2"
}

run "converged_defaults_apply" {
  command = apply

  assert {
    condition     = length(output.cluster_resource_id) > 0
    error_message = "The cluster resource ID must not be empty."
  }

  assert {
    condition = (
      length(keys(output.logical_network_ids)) == 1 &&
      contains(keys(output.logical_network_ids), "ln-enabled") &&
      !contains(keys(output.logical_network_ids), "ln-disabled")
    )
    error_message = "Only the enabled logical network must appear in the output."
  }

  assert {
    condition     = length(keys(output.image_ids)) == 1 && contains(keys(output.image_ids), "img-contoso-test")
    error_message = "The configured image must be the only image in the output."
  }
}

run "local_identity_is_rejected" {
  command = plan

  variables {
    identity_model = "local_identity"
  }

  expect_failures = [var.identity_model]
}

run "san_is_rejected" {
  command = plan

  variables {
    storage_architecture = "san"
  }

  expect_failures = [var.storage_architecture]
}

run "two_management_intents_are_rejected" {
  command = plan

  variables {
    network_intents = [
      {
        name        = "intent-a"
        trafficType = ["Management", "Compute"]
        adapter     = ["Port1", "Port2"]
      },
      {
        name        = "intent-b"
        trafficType = ["Management", "Storage"]
        adapter     = ["Port3", "Port4"]
      },
    ]
  }

  expect_failures = [var.network_intents]
}

run "management_and_compute_storage_split_is_rejected" {
  command = plan

  variables {
    network_intents = [
      {
        name        = "management"
        trafficType = ["Management"]
        adapter     = ["Port1", "Port2"]
      },
      {
        name        = "compute_storage"
        trafficType = ["Compute", "Storage"]
        adapter     = ["Port3", "Port4"]
      },
    ]
  }

  expect_failures = [var.network_intents]
}

run "three_separate_intents_are_rejected" {
  command = plan

  variables {
    network_intents = [
      {
        name        = "management"
        trafficType = ["Management"]
        adapter     = ["Port1", "Port2"]
      },
      {
        name        = "compute"
        trafficType = ["Compute"]
        adapter     = ["Port3", "Port4"]
      },
      {
        name        = "storage"
        trafficType = ["Storage"]
        adapter     = ["Port5", "Port6"]
      }
    ]
  }

  expect_failures = [var.network_intents]
}

run "bad_configuration_mode_is_rejected" {
  command = plan

  variables {
    storage_configuration_mode = "bogus"
  }

  expect_failures = [var.storage_configuration_mode]
}

run "single_converged_intent" {
  command = apply

  variables {
    network_intents = [
      {
        name        = "intent-a"
        trafficType = ["Management", "Compute", "Storage"]
        adapter     = ["Port1", "Port2"]
      },
    ]
  }
}

run "no_images_no_networks" {
  command = apply

  variables {
    logical_networks = []
    vm_images        = []
  }

  assert {
    condition     = length(output.logical_network_ids) == 0
    error_message = "No logical network IDs should be returned when none are configured."
  }

  assert {
    condition     = length(output.image_ids) == 0
    error_message = "No image IDs should be returned when none are configured."
  }
}

run "existing_key_vault" {
  command = apply

  variables {
    create_key_vault = false
  }
}
