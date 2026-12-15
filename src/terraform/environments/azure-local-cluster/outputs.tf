# =============================================================================
# Azure Local resource identifiers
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
# =============================================================================

output "cluster_resource_id" {
  description = "Resource ID of the Azure Local cluster."
  value       = module.cluster.resource_id
}

output "custom_location_id" {
  description = "Resource ID of the cluster custom location."
  value       = module.cluster.customlocation.id
}

output "logical_network_ids" {
  description = "Logical network resource IDs keyed by network name."
  value       = { for name, network in module.logical_network : name => network.resource_id }
}

output "image_ids" {
  description = "Marketplace gallery image resource IDs keyed by image name."
  value       = { for name, image in azurerm_stack_hci_marketplace_gallery_image.this : name => image.id }
}
