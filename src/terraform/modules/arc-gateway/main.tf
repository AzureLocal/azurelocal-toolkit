# =============================================================================
# arc-gateway - Azure Arc gateway (task: 02-azure-foundation phase 04 task 08,
# New-ArcGateway.ps1). azurerm has no resource for it, so the module uses azapi.
# Creation takes 10 to 30 minutes. The one gateway type Microsoft offers is Public.
#
# Built from Microsoft's standard:
#   Microsoft Learn: About Azure Arc gateway for Azure Local (create and delete the Arc gateway resource)
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-arc-gateway-overview
#   Microsoft Learn: Microsoft.HybridCompute gateways 2025-06-01 (the resource type and its AzAPI definition)
#     https://learn.microsoft.com/azure/templates/microsoft.hybridcompute/2025-06-01/gateways
# Azure Verified Modules (AVM): none for Terraform. The AVM Terraform resource index has no module for Microsoft.HybridCompute/gateways
# (only avm-res-hybridcompute-machine, Proposed); the Bicep module avm/res/hybrid-compute/gateway exists. So the resource is an azapi_resource
# of the API version above. Recheck each release: when a Terraform AVM module for the gateway is Available, replace it.
# =============================================================================

resource "azapi_resource" "gateway" {
  type      = "Microsoft.HybridCompute/gateways@2025-06-01"
  name      = var.name
  parent_id = var.resource_group_id
  location  = var.location
  tags      = var.tags

  body = {
    properties = {
      gatewayType     = "Public"
      allowedFeatures = var.allowed_features
    }
  }

  response_export_values = ["properties.gatewayId", "properties.gatewayEndpoint"]

  timeouts {
    create = "60m"
    delete = "60m"
  }
}
