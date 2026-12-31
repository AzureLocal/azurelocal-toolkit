# =============================================================================
# Inputs for the Azure Local cluster, logical networks, and Marketplace images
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

variable "tenant_id" {
  description = "Tenant used for OIDC authentication and the cluster deployment."
  type        = string
}

variable "subscription_id" {
  description = "Subscription containing the Azure Local resources."
  type        = string
}

variable "location" {
  description = "Azure location for the resources."
  type        = string
}

variable "resource_group_name" {
  description = "Name of the existing resource group for the Azure Local instance."
  type        = string
}

variable "tags" {
  description = "Tags applied to supported resources."
  type        = map(string)
  default     = {}
}

variable "identity_model" {
  description = "Identity provider choice for the Azure Local deployment."
  type        = string

  validation {
    condition     = var.identity_model == "active_directory"
    error_message = "The cluster module supports only Active Directory: domain_fqdn and adou_path are required, and it has no identity provider input. Local identity needs another route."
  }
}

variable "storage_architecture" {
  description = "Storage architecture choice for the Azure Local deployment."
  type        = string

  validation {
    condition     = var.storage_architecture == "s2d"
    error_message = "The cluster module has no SAN input; its storage architecture is Storage Spaces Direct."
  }
}

variable "cluster_name" {
  description = "Azure Local cluster name."
  type        = string
}

variable "naming_prefix" {
  description = "Naming prefix and site ID passed to the cluster module."
  type        = string
}

variable "custom_location_name" {
  description = "Custom location name for the cluster."
  type        = string
}

variable "hci_resource_provider_object_id" {
  description = "Object ID of the Azure Local resource provider service principal. Empty looks it up in the directory."
  type        = string
  default     = ""
}

variable "servers" {
  description = "Arc-registered servers that will form the cluster."
  type = list(object({
    name             = string
    ipv4Address      = string
    arc_machine_name = optional(string)
  }))
}

variable "domain_fqdn" {
  description = "Active Directory domain for the cluster deployment."
  type        = string
}

variable "adou_path" {
  description = "Active Directory organizational unit path for the cluster."
  type        = string
}

variable "dns_servers" {
  description = "DNS servers for the cluster management network."
  type        = list(string)
}

variable "default_gateway" {
  description = "Default gateway for the cluster management network."
  type        = string
}

variable "subnet_mask" {
  description = "Subnet mask for the cluster management network."
  type        = string
}

variable "starting_address" {
  description = "First address in the cluster management address range."
  type        = string
}

variable "ending_address" {
  description = "Last address in the cluster management address range."
  type        = string
}

variable "network_intents" {
  description = "Network intents, one entry each, in the shape of the ARM template's intentList."
  type = list(object({
    name                               = string
    trafficType                        = list(string)
    adapter                            = list(string)
    overrideVirtualSwitchConfiguration = bool
    virtualSwitchConfigurationOverrides = object({
      enableIov              = string
      loadBalancingAlgorithm = string
    })
    overrideQosPolicy = bool
    qosPolicyOverrides = object({
      priorityValue8021Action_Cluster = string
      priorityValue8021Action_SMB     = string
      bandwidthPercentage_SMB         = string
    })
    overrideAdapterProperty = bool
    adapterPropertyOverrides = object({
      jumboPacket             = string
      networkDirect           = string
      networkDirectTechnology = string
    })
  }))

  validation {
    condition     = length([for intent in var.network_intents : intent if contains(intent.trafficType, "Management")]) == 1
    error_message = "Exactly one intent carries Management traffic."
  }

  validation {
    condition     = length([for intent in var.network_intents : intent if contains(intent.trafficType, "Storage")]) == 1
    error_message = "Exactly one intent carries Storage traffic."
  }

  validation {
    condition     = length(flatten([for intent in var.network_intents : intent.adapter])) == length(distinct(flatten([for intent in var.network_intents : intent.adapter])))
    error_message = "Each adapter belongs to one intent only."
  }
}

variable "storage_networks" {
  description = "Storage network definitions and their adapter and VLAN mappings."
  type = list(object({
    name               = string
    networkAdapterName = string
    vlanId             = number
  }))
}

variable "storage_connectivity_switchless" {
  description = "Whether the cluster uses switchless storage connectivity."
  type        = bool
  default     = false
}

variable "storage_configuration_mode" {
  description = "Cluster deployment configuration mode."
  type        = string

  validation {
    condition     = contains(["express", "infra_only", "keep_storage"], var.storage_configuration_mode)
    error_message = "storage_configuration_mode must be express, infra_only, or keep_storage."
  }
}

variable "witness_storage_account_name" {
  description = "Storage account name for the cluster witness."
  type        = string
}

variable "keyvault_name" {
  description = "Key Vault name passed to the cluster module."
  type        = string
}

variable "create_key_vault" {
  description = "Whether the cluster module creates its Key Vault."
  type        = bool
}

variable "deployment_user" {
  description = "Active Directory deployment user."
  type        = string
}

variable "local_admin_user" {
  description = "Local administrator user for the cluster deployment."
  type        = string
}

variable "credentials_key_vault_resource_group_name" {
  description = "Resource group containing the Key Vaults holding deployment passwords."
  type        = string
}

variable "deployment_user_password_key_vault_name" {
  description = "Name of the Key Vault holding the deployment user password."
  type        = string
}

variable "deployment_user_password_secret_name" {
  description = "Name of the deployment user password secret."
  type        = string
}

variable "local_admin_password_key_vault_name" {
  description = "Name of the Key Vault holding the local administrator password."
  type        = string
}

variable "local_admin_password_secret_name" {
  description = "Name of the local administrator password secret."
  type        = string
}

variable "logical_networks" {
  description = "Logical networks to create on the cluster custom location."
  type = list(object({
    name                 = string
    enabled              = optional(bool)
    ip_allocation_method = optional(string)
    vlan_id              = optional(number)
    address_prefix       = optional(string)
    gateway              = optional(string)
    dns_servers          = optional(list(string))
    ip_pool = optional(object({
      start = optional(string)
      end   = optional(string)
    }))
    vm_switch_name = string
  }))
  default = []
}

variable "vm_images" {
  description = "Azure Marketplace gallery images to create for Azure Local VMs."
  type = list(object({
    name         = string
    publisher    = string
    offer        = string
    sku          = string
    version      = string
    os_type      = string
    storage_path = optional(string)
  }))
  default = []
}

variable "image_hyperv_generation" {
  description = "Hyper-V generation for Marketplace images; Azure Local Marketplace guidance lists generation-two SKUs."
  type        = string
  default     = "V2"
}

variable "drift_control_enforced" {
  description = "Re-apply the security baseline regularly (driftControlEnforced)."
  type        = bool
}

variable "credential_guard_enforced" {
  description = "Credential Guard (credentialGuardEnforced)."
  type        = bool
}

variable "smb_signing_enforced" {
  description = "SMB signing (smbSigningEnforced)."
  type        = bool
}

variable "smb_cluster_encryption" {
  description = "Encrypt the SMB traffic inside the cluster (smbClusterEncryption)."
  type        = bool
}

variable "bitlocker_boot_volume" {
  description = "BitLocker on the OS volume (bitlockerBootVolume)."
  type        = bool
}

variable "bitlocker_data_volumes" {
  description = "BitLocker on the data volumes (bitlockerDataVolumes)."
  type        = bool
}

variable "wdac_enforced" {
  description = "Application Control (wdacEnforced)."
  type        = bool
}

variable "streaming_data_client" {
  description = "Telemetry to Microsoft (streamingDataClient)."
  type        = bool
}

variable "eu_location" {
  description = "Keep the telemetry in the European Union (euLocation)."
  type        = bool
}

variable "episodic_data_upload" {
  description = "Upload diagnostic data when needed (episodicDataUpload)."
  type        = bool
}

variable "keyvault_soft_delete_retention_days" {
  description = "Soft-delete retention of the Key Vault the deployment creates (softDeleteRetentionDays)."
  type        = number
}

variable "storage_account_type" {
  description = "SKU of the cloud witness storage account (storageAccountType)."
  type        = string
}

variable "validate_timeout_minutes" {
  description = "How long the apply waits for the validation."
  type        = number
}

variable "deploy_timeout_minutes" {
  description = "How long the apply waits for the deployment."
  type        = number
}

variable "sbe_partner_info" {
  description = "Solution Builder Extension details, as the ARM template's sbePartnerInfo. Invoke-AzureLocalTerraformDeployment.ps1 writes it. Null sends none."
  type        = any
  default     = null
}

variable "deployment_user_password_key_vault_id" {
  description = "Resource ID of the Key Vault holding the deployment user password; Invoke-AzureLocalTerraformDeployment.ps1 writes it. Null looks the vault up by name in the provider's subscription."
  type        = string
  default     = null
}

variable "local_admin_password_key_vault_id" {
  description = "Resource ID of the Key Vault holding the local administrator password; Invoke-AzureLocalTerraformDeployment.ps1 writes it. Null looks the vault up by name in the provider's subscription."
  type        = string
  default     = null
}
