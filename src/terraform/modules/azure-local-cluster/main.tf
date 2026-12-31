# =============================================================================
# azure-local-cluster - the cluster, its validation and its deployment
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

# The Arc machine of each node. After zero touch provisioning it is not named after the node.
data "azurerm_arc_machine" "arcservers" {
  for_each = { for server in var.servers : server.name => coalesce(server.arc_machine_name, server.name) }

  name                = each.value
  resource_group_name = local.resource_group_name
}

# Every machine is registered as an edge device before the validation. A PUT, as the template sends it: after zero touch
# provisioning the edge device can exist already, and azapi_resource refuses to create a resource that exists.
resource "azapi_resource_action" "edge_device" {
  for_each = data.azurerm_arc_machine.arcservers

  type        = "Microsoft.AzureStackHCI/edgeDevices@2025-09-15-preview"
  resource_id = "${each.value.id}/providers/Microsoft.AzureStackHCI/edgeDevices/default"
  method      = "PUT"
  body = {
    kind       = "HCI"
    properties = {}
  }

  depends_on = [azurerm_role_assignment.hci_resource_provider]
}

resource "azapi_resource" "cluster" {
  type      = "Microsoft.AzureStackHCI/clusters@2025-09-15-preview"
  name      = var.name
  parent_id = var.resource_group_id
  location  = var.location
  tags      = var.tags
  body = {
    properties = {}
  }

  identity {
    type = "SystemAssigned"
  }

  lifecycle {
    ignore_changes = [body.properties, identity[0]]

    precondition {
      condition     = !contains([for server in var.servers : lower(server.name)], lower(var.name))
      error_message = "The cluster name must differ from every node name."
    }
  }

  depends_on = [
    azurerm_key_vault.deployment,
    azapi_resource_action.edge_device,
  ]
}

# The first request validates the deployment. The apply stops here when the validation fails, also when Azure ends the
# request without an error but reports a failed validation.
resource "azapi_resource" "validation" {
  type      = "Microsoft.AzureStackHCI/clusters/deploymentSettings@2025-09-15-preview"
  name      = "default"
  parent_id = azapi_resource.cluster.id
  body = {
    properties = {
      # Both lists in the order of var.servers.
      arcNodeResourceIds = [for server in var.servers : data.azurerm_arc_machine.arcservers[server.name].id]
      deploymentMode     = "Validate"
      deploymentConfiguration = {
        version = "10.0.0.0"
        scaleUnits = [
          merge(
            { deploymentData = local.deployment_data },
            var.sbe_partner_info == null ? {} : { sbePartnerInfo = var.sbe_partner_info }
          )
        ]
      }
    }
  }

  response_export_values = { status = "properties.reportedProperties.validationStatus.status" }

  timeouts {
    create = "${var.validate_timeout_minutes}m"
  }

  lifecycle {
    ignore_changes = [body.properties.deploymentMode]

    postcondition {
      condition     = !can(regex("(?i)(error|fail|cancel)", self.output.status))
      error_message = "Azure reports that the validation of the deployment failed. The steps are in the portal: the cluster resource, Deployments."
    }
  }

  depends_on = [
    azapi_resource_action.key_vault_secret,
    azurerm_role_assignment.machine,
  ]
}

# The second request, on the same resource, deploys what was validated.
resource "azapi_update_resource" "deployment" {
  type      = "Microsoft.AzureStackHCI/clusters/deploymentSettings@2025-09-15-preview"
  name      = "default"
  parent_id = azapi_resource.cluster.id
  body = {
    properties = {
      deploymentMode = "Deploy"
    }
  }

  response_export_values = { status = "properties.reportedProperties.deploymentStatus.status" }

  timeouts {
    create = "${var.deploy_timeout_minutes}m"
  }

  lifecycle {
    postcondition {
      condition     = !can(regex("(?i)(error|fail|cancel)", self.output.status))
      error_message = "Azure reports that the deployment failed. The steps are in the portal: the cluster resource, Deployments."
    }
  }

  depends_on = [azapi_resource.validation]
}

data "azapi_resource" "custom_location" {
  type      = "Microsoft.ExtendedLocation/customLocations@2021-08-15"
  name      = var.custom_location_name
  parent_id = var.resource_group_id

  depends_on = [azapi_update_resource.deployment]
}
