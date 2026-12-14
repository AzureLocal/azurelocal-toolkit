// Azure Local marketplace images: Azure Marketplace VM images downloaded to the storage of the instance, for Azure Local virtual machines.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-image-azure-marketplace
// Scripts: New-VmImage.ps1 and New-VmImage.azcli.ps1 (phase 06 post deployment, task 06).
// Uses the Azure Verified Module (AVM) avm/res/azure-stack-hci/marketplace-gallery-image, version 0.1.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/azure-stack-hci/marketplace-gallery-image
// Deploy it after the instance exists: it needs the custom location of the instance. The download takes a long time and fills the storage path.
// Nothing here was deployed against Azure.
targetScope = 'resourceGroup'

@export()
type vmImageType = {
  @description('Name of the image resource (storage.vm_images[].name).')
  name: string
  @description('Publisher of the Marketplace image (storage.vm_images[].publisher).')
  publisher: string
  @description('Offer of the Marketplace image (storage.vm_images[].offer).')
  offer: string
  @description('SKU of the Marketplace image (storage.vm_images[].sku).')
  sku: string
  @description('Version of the image, for example latest (storage.vm_images[].version).')
  version: string
  @description('Windows or Linux (storage.vm_images[].os_type).')
  osType: 'Windows' | 'Linux'
  @description('Name of the storage path (storage container) the image is stored on (storage.vm_images[].storage_path). Empty: the default of the instance.')
  storagePath: string?
}

@description('storage.vm_images[]')
param vmImages vmImageType[]

@description('azure.custom_location: name of the custom location of the instance, in this resource group.')
param customLocationName string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

var customLocationResourceId = resourceId('Microsoft.ExtendedLocation/customLocations', customLocationName)

module image 'br/public:avm/res/azure-stack-hci/marketplace-gallery-image:0.1.0' = [
  for (img, i) in vmImages: {
    name: 'avm-marketplace-image-${i}'
    params: {
      name: img.name
      location: location
      tags: tags
      customLocationResourceId: customLocationResourceId
      identifier: {
        publisher: img.publisher
        offer: img.offer
        sku: img.sku
      }
      version: {
        name: img.version
      }
      osType: img.osType
      containerResourceId: empty(img.?storagePath) ? null : resourceId('Microsoft.AzureStackHCI/storageContainers', img.?storagePath ?? '')
      enableTelemetry: false
    }
  }
]

output imageIds array = [for (img, i) in vmImages: image[i].outputs.resourceId]
