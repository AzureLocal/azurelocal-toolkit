# The toolkit's changes to the module, checked against Microsoft's quickstart template (create-cluster). No Azure call is made.
# From the module folder: terraform init && terraform test
#
# azurerm and azuread are mocked. azapi is mocked too, except in the schema run: there the real provider
# plans with an empty identity, which checks the request bodies against the API schema it carries and does not sign in.

mock_provider "azurerm" {
  mock_data "azurerm_role_assignments" {
    defaults = { role_assignments = [] }
  }
  mock_data "azurerm_key_vault" {
    defaults = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.KeyVault/vaults/kv-contoso-test"
      vault_uri = "https://kv-contoso-test.vault.contoso.test/"
    }
  }
  mock_resource "azurerm_key_vault" {
    defaults = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.KeyVault/vaults/kv-contoso-test"
      vault_uri = "https://kv-contoso-test.vault.contoso.test/"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.Storage/storageAccounts/stcontosowitness01"
      primary_access_key    = "mock-key"
      primary_blob_endpoint = "https://stcontosowitness01.blob.storage.contoso.test/"
    }
  }
}

mock_provider "azapi" {
  mock_data "azapi_resource_list" {
    defaults = { output = { value = [] } }
  }
  mock_data "azapi_resource" {
    defaults = {
      id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.ExtendedLocation/customLocations/cl-contoso-test"
      output = {}
    }
  }
  mock_resource "azapi_resource" {
    defaults = {
      id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.AzureStackHCI/clusters/hci-contoso"
      output = {}
    }
  }
}

provider "azapi" {
  alias           = "schema_only"
  tenant_id       = "00000000-0000-0000-0000-000000000000"
  subscription_id = "00000000-0000-0000-0000-000000000000"
  client_id       = "00000000-0000-0000-0000-000000000000"
  oidc_token      = "not-a-token"
  use_oidc        = true
  use_cli         = false
  use_msi         = false
}

mock_provider "azuread" {}

# The Arc machines carry other names than the nodes, and sort in the other order.
override_data {
  target = data.azurerm_arc_machine.arcservers["node-b"]
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.HybridCompute/machines/arc-1"
    identity = [{ principal_id = "00000000-0000-0000-0000-00000000000b", tenant_id = "00000000-0000-0000-0000-000000000000", type = "SystemAssigned" }]
  }
}

override_data {
  target = data.azurerm_arc_machine.arcservers["node-a"]
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test/providers/Microsoft.HybridCompute/machines/arc-2"
    identity = [{ principal_id = "00000000-0000-0000-0000-00000000000a", tenant_id = "00000000-0000-0000-0000-000000000000", type = "SystemAssigned" }]
  }
}

variables {
  name                 = "hci-contoso"
  location             = "eastus"
  resource_group_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test"
  naming_prefix        = "contoso"
  tags                 = {}
  subnet_mask          = "255.255.255.0"
  custom_location_name = "cl-contoso-test"
  tenant_id            = "00000000-0000-0000-0000-000000000000"
  servers = [
    { name = "node-b", ipv4Address = "192.0.2.12", arc_machine_name = "arc-1" },
    { name = "node-a", ipv4Address = "192.0.2.11", arc_machine_name = "arc-2" },
  ]
  domain_fqdn      = "contoso.test"
  adou_path        = "OU=HCI,DC=contoso,DC=test"
  dns_servers      = ["192.0.2.53"]
  default_gateway  = "192.0.2.1"
  starting_address = "192.0.2.100"
  ending_address   = "192.0.2.150"
  network_intents = [
    {
      name                                = "management", trafficType = ["Management"], adapter = ["Port1", "Port2"]
      overrideVirtualSwitchConfiguration  = false
      virtualSwitchConfigurationOverrides = { enableIov = "", loadBalancingAlgorithm = "" }
      overrideQosPolicy                   = false
      qosPolicyOverrides                  = { priorityValue8021Action_Cluster = "7", priorityValue8021Action_SMB = "3", bandwidthPercentage_SMB = "50" }
      overrideAdapterProperty             = true
      adapterPropertyOverrides            = { jumboPacket = "1514", networkDirect = "Disabled", networkDirectTechnology = "" }
    },
    {
      name                                = "compute", trafficType = ["Compute"], adapter = ["Port3", "Port4"]
      overrideVirtualSwitchConfiguration  = false
      virtualSwitchConfigurationOverrides = { enableIov = "", loadBalancingAlgorithm = "" }
      overrideQosPolicy                   = false
      qosPolicyOverrides                  = { priorityValue8021Action_Cluster = "7", priorityValue8021Action_SMB = "3", bandwidthPercentage_SMB = "50" }
      overrideAdapterProperty             = true
      adapterPropertyOverrides            = { jumboPacket = "1514", networkDirect = "Disabled", networkDirectTechnology = "" }
    },
    {
      name                                = "storage", trafficType = ["Storage"], adapter = ["Port5", "Port6"]
      overrideVirtualSwitchConfiguration  = false
      virtualSwitchConfigurationOverrides = { enableIov = "", loadBalancingAlgorithm = "" }
      overrideQosPolicy                   = true
      qosPolicyOverrides                  = { priorityValue8021Action_Cluster = "7", priorityValue8021Action_SMB = "3", bandwidthPercentage_SMB = "50" }
      overrideAdapterProperty             = true
      adapterPropertyOverrides            = { jumboPacket = "9014", networkDirect = "Enabled", networkDirectTechnology = "iWARP" }
    },
  ]
  storage_networks = [
    { name = "storage-1", networkAdapterName = "Port5", vlanId = "711" },
    { name = "storage-2", networkAdapterName = "Port6", vlanId = "712" },
  ]
  storage_connectivity_switchless     = false
  configuration_mode                  = "Express"
  drift_control_enforced              = true
  credential_guard_enforced           = true
  smb_signing_enforced                = true
  smb_cluster_encryption              = false
  bitlocker_boot_volume               = true
  bitlocker_data_volumes              = true
  wdac_enforced                       = true
  streaming_data_client               = true
  eu_location                         = false
  episodic_data_upload                = true
  create_key_vault                    = false
  keyvault_name                       = "kv-contoso-test"
  keyvault_soft_delete_retention_days = 30
  witness_storage_account_name        = "stcontosowitness01"
  storage_account_type                = "Standard_LRS"
  hci_resource_provider_object_id     = "00000000-0000-0000-0000-0000000000ff"
  deployment_user                     = "lcm-user"
  deployment_user_password            = "mock-value"
  local_admin_user                    = "local-user"
  local_admin_password                = "mock-value"
  validate_timeout_minutes            = 90
  deploy_timeout_minutes              = 360
  sbe_partner_info = {
    sbeDeploymentInfo = { version = "4.1.0.0", family = "Family", publisher = "Contoso", sbeManifestSource = "", sbeManifestCreationDate = null }
    partnerProperties = [{ name = "property", value = "value" }]
    credentialList    = []
  }
}

run "sends_what_the_template_sends" {
  command = apply

  assert {
    condition     = azapi_resource.validation.body.properties.arcNodeResourceIds == [for name in ["arc-1", "arc-2"] : "${var.resource_group_id}/providers/Microsoft.HybridCompute/machines/${name}"]
    error_message = "The Arc machines must be sent by their Arc names, in the order of the servers."
  }
  assert {
    condition     = [for node in azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].deploymentData.physicalNodes : node.name] == ["node-b", "node-a"]
    error_message = "The physical nodes must be sent by their node names, in the order of the servers."
  }
  assert {
    condition     = length(azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].deploymentData.hostNetwork.intents) == 3
    error_message = "All three intents must be sent."
  }
  assert {
    condition     = azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].sbePartnerInfo.sbeDeploymentInfo.version == "4.1.0.0"
    error_message = "The SBE details must sit beside the deployment data in the scale unit."
  }
  assert {
    condition = alltrue([
      for type in [azapi_resource.validation.type, azapi_update_resource.deployment.type, azapi_resource.cluster.type, azapi_resource_action.edge_device["node-a"].type] :
      endswith(type, "@2025-09-15-preview")
    ])
    error_message = "The cluster, its deployment settings and the edge devices use the API version of Microsoft's template."
  }
  assert {
    condition     = azapi_resource_action.edge_device["node-b"].resource_id == "${var.resource_group_id}/providers/Microsoft.HybridCompute/machines/arc-1/providers/Microsoft.AzureStackHCI/edgeDevices/default" && azapi_resource_action.edge_device["node-b"].method == "PUT" && azapi_resource_action.edge_device["node-b"].body.kind == "HCI"
    error_message = "Every machine must be registered as an edge device, on its Arc machine."
  }
  assert {
    condition     = toset(keys(azapi_resource_action.key_vault_secret)) == toset(["AzureStackLCMUserCredential", "LocalAdminCredential", "WitnessStorageKey"])
    error_message = "The three secrets of the template, and no DefaultARBApplication."
  }
  assert {
    condition     = nonsensitive(azapi_resource_action.key_vault_secret["AzureStackLCMUserCredential"].body.properties.value) == base64encode("lcm-user:mock-value") && nonsensitive(azapi_resource_action.key_vault_secret["WitnessStorageKey"].body.properties.value) == base64encode("mock-key")
    error_message = "The secrets hold user:password, and the storage key, in base64."
  }
  assert {
    condition = alltrue([
      for secret in azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].deploymentData.secrets :
      secret.secretLocation == "https://kv-contoso-test.vault.contoso.test/secrets/${secret.secretName}" && endswith(azapi_resource_action.key_vault_secret[secret.eceSecretName].resource_id, "/vaults/kv-contoso-test/secrets/${secret.secretName}")
    ])
    error_message = "The deployment must be given the addresses of the secrets that were written."
  }
  assert {
    condition     = toset([for assignment in azurerm_role_assignment.machine : "${assignment.principal_id}/${element(split("/", assignment.role_definition_id), 6)}"]) == toset(flatten([for principal in ["00000000-0000-0000-0000-00000000000a", "00000000-0000-0000-0000-00000000000b"] : [for role in ["4633458b-17de-408a-b874-0445c86b69e6", "865ae368-6a45-4bd1-8fbf-0d5151f56fc1", "c99c945f-8bd1-4fb1-a903-01460aae6068"] : "${principal}/${role}"]]))
    error_message = "Each machine gets the three roles of the template."
  }
  assert {
    condition     = endswith(azurerm_role_assignment.hci_resource_provider["hci_rp"].role_definition_id, "/f5819b54-e033-4d82-ac66-4fec3cbf3f4c") && azurerm_role_assignment.hci_resource_provider["hci_rp"].principal_id == var.hci_resource_provider_object_id
    error_message = "The resource provider gets Azure Connected Machine Resource Manager."
  }
}

# One plan: two assignments that exist under names of their own, one on the subscription, and one this module made earlier.
run "role_assignments_that_exist_are_left_alone" {
  command = plan

  override_data {
    target = data.azurerm_role_assignments.resource_group
    values = {
      role_assignments = [
        {
          condition             = "", condition_version = "", delegated_managed_identity_resource_id = "", description = "", principal_type = "ServicePrincipal", role_assignment_id = ""
          principal_id          = "00000000-0000-0000-0000-0000000000ff"
          role_assignment_name  = "11111111-1111-1111-1111-111111111111"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/RG-Contoso-Test"
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/f5819b54-e033-4d82-ac66-4fec3cbf3f4c"
        },
        {
          condition             = "", condition_version = "", delegated_managed_identity_resource_id = "", description = "", principal_type = "ServicePrincipal", role_assignment_id = ""
          principal_id          = "00000000-0000-0000-0000-00000000000a"
          role_assignment_name  = "22222222-2222-2222-2222-222222222222"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test"
          role_definition_id    = "/providers/Microsoft.Authorization/roleDefinitions/865AE368-6a45-4bd1-8fbf-0d5151f56fc1"
        },
        {
          condition             = "", condition_version = "", delegated_managed_identity_resource_id = "", description = "", principal_type = "ServicePrincipal", role_assignment_id = ""
          principal_id          = "00000000-0000-0000-0000-00000000000b"
          role_assignment_name  = "33333333-3333-3333-3333-333333333333"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000"
          role_definition_id    = "/providers/Microsoft.Authorization/roleDefinitions/865ae368-6a45-4bd1-8fbf-0d5151f56fc1"
        },
        {
          condition             = "", condition_version = "", delegated_managed_identity_resource_id = "", description = "", principal_type = "ServicePrincipal", role_assignment_id = ""
          principal_id          = "00000000-0000-0000-0000-00000000000b"
          role_assignment_name  = uuidv5("url", "/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/rg-contoso-test/00000000-0000-0000-0000-00000000000b/c99c945f-8bd1-4fb1-a903-01460aae6068")
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-contoso-test"
          role_definition_id    = "/providers/Microsoft.Authorization/roleDefinitions/c99c945f-8bd1-4fb1-a903-01460aae6068"
        },
      ]
    }
  }

  assert {
    condition     = length(azurerm_role_assignment.hci_resource_provider) == 0
    error_message = "An assignment of the resource provider that something else made must not be made again."
  }
  assert {
    condition     = !contains(keys(azurerm_role_assignment.machine), "node-a/device_management")
    error_message = "An assignment of a machine that something else made must not be made again."
  }
  assert {
    condition     = contains(keys(azurerm_role_assignment.machine), "node-b/device_management")
    error_message = "An assignment on the subscription does not conflict with one on the resource group."
  }
  assert {
    condition     = contains(keys(azurerm_role_assignment.machine), "node-b/infra_vms")
    error_message = "An assignment that this module made earlier must stay in the plan, or the next apply would remove it."
  }
}

run "no_sbe" {
  command = apply

  variables {
    sbe_partner_info = null
  }

  assert {
    condition     = !can(azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].sbePartnerInfo)
    error_message = "Without an SBE nothing is sent for it."
  }
}

run "bodies_fit_the_api_schema" {
  command = plan
  # A state of its own: there is nothing to read in Azure, so the provider makes no call.
  state_key = "schema"

  providers = {
    azurerm = azurerm
    azuread = azuread
    azapi   = azapi.schema_only
  }

  # Known while planning, so the whole body is known and is checked.
  override_resource {
    target          = azurerm_storage_account.witness
    override_during = plan
    values = {
      primary_access_key    = "mock-key"
      primary_blob_endpoint = "https://stcontosowitness01.blob.storage.contoso.test/"
    }
  }

  assert {
    condition     = azapi_resource.validation.body.properties.deploymentMode == "Validate"
    error_message = "The first request must be a validation."
  }
}

run "new_key_vault_as_the_template" {
  command = apply

  variables {
    create_key_vault = true
  }

  assert {
    condition     = azurerm_key_vault.deployment[0].enable_rbac_authorization && !azurerm_key_vault.deployment[0].purge_protection_enabled && azurerm_key_vault.deployment[0].soft_delete_retention_days == 30
    error_message = "The vault uses Azure RBAC, the retention of the file, and no purge protection."
  }
  assert {
    condition     = azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].deploymentData.cluster.azureServiceEndpoint == "storage.contoso.test"
    error_message = "The storage suffix must come from the witness account, not from a fixed cloud."
  }
}

run "cluster_named_as_a_node_is_rejected" {
  command   = plan
  state_key = "rejected"

  variables {
    name = "NODE-A"
  }

  expect_failures = [azapi_resource.cluster]
}

run "a_validation_that_failed_stops_the_apply" {
  command   = apply
  state_key = "failed"

  override_resource {
    target = azapi_resource.validation
    values = { output = { status = "Failed" } }
  }

  expect_failures = [azapi_resource.validation]
}
