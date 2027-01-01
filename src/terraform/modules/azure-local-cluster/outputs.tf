# =============================================================================
# azure-local-cluster - what the root reads
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

output "resource_id" {
  description = "Resource ID of the cluster."
  value       = azapi_resource.cluster.id
}

output "customlocation" {
  description = "The custom location the deployment created."
  value       = data.azapi_resource.custom_location
}

output "network_intents" {
  description = "The network intents sent to the deployment."
  value       = azapi_resource.validation.body.properties.deploymentConfiguration.scaleUnits[0].deploymentData.hostNetwork.intents
}
