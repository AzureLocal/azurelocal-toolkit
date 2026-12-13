# =============================================================================
# arc-gateway - Azure Arc gateway (task: 02-azure-foundation phase 04 task 08,
# New-ArcGateway.ps1). azurerm has no resource for it, so the module uses azapi.
# Creation takes 10 to 30 minutes. The one gateway type Microsoft offers is Public.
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
