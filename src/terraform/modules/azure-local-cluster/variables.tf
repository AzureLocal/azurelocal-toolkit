# =============================================================================
# azure-local-cluster - inputs. None has a default: every value comes from the root.
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

variable "name" {
  description = "Name of the cluster. It must be the name Active Directory was prepared for."
  type        = string

  validation {
    condition     = length(var.name) >= 1 && length(var.name) <= 15
    error_message = "The cluster name has 1 to 15 characters."
  }
}

variable "resource_group_id" {
  description = "Resource ID of the resource group that holds the Arc machines and the cluster."
  type        = string
}

variable "location" {
  description = "Azure region of the cluster."
  type        = string
}

variable "tenant_id" {
  description = "Tenant of the Key Vault."
  type        = string
}

variable "tags" {
  description = "Tags of the cluster, the Key Vault and the witness storage account."
  type        = map(string)
}

variable "servers" {
  description = "The nodes: name, management address, and the name of the Arc machine when it is not the name of the node."
  type = list(object({
    name             = string
    ipv4Address      = string
    arc_machine_name = optional(string)
  }))
}

variable "naming_prefix" {
  description = "Naming prefix of the deployment: 1 to 8 letters, digits and hyphens."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,8}$", var.naming_prefix))
    error_message = "The naming prefix has 1 to 8 letters, digits or hyphens."
  }
}

variable "domain_fqdn" {
  description = "Active Directory domain."
  type        = string
}

variable "adou_path" {
  description = "Organizational unit of the deployment."
  type        = string
}

variable "custom_location_name" {
  description = "Name of the custom location the deployment creates."
  type        = string
}

variable "dns_servers" {
  description = "DNS servers of the management network."
  type        = list(string)
}

variable "default_gateway" {
  description = "Default gateway of the management network."
  type        = string
}

variable "subnet_mask" {
  description = "Subnet mask of the management network."
  type        = string
}

variable "starting_address" {
  description = "First address of the infrastructure pool."
  type        = string
}

variable "ending_address" {
  description = "Last address of the infrastructure pool."
  type        = string
}

variable "network_intents" {
  description = "The network intents, any number of them, in the shape of the template's intentList."
  type        = any
}

variable "storage_networks" {
  description = "The storage networks, in the shape of the template's storageNetworkList. The addresses are automatic."
  type = list(object({
    name               = string
    networkAdapterName = string
    vlanId             = string
  }))
}

variable "storage_connectivity_switchless" {
  description = "Whether the storage adapters are connected without a switch."
  type        = bool
}

variable "configuration_mode" {
  description = "Storage configuration: Express, InfraOnly or KeepStorage."
  type        = string
}

variable "drift_control_enforced" {
  description = "Security: re-apply the security baseline."
  type        = bool
}

variable "credential_guard_enforced" {
  description = "Security: Credential Guard."
  type        = bool
}

variable "smb_signing_enforced" {
  description = "Security: SMB signing."
  type        = bool
}

variable "smb_cluster_encryption" {
  description = "Security: encrypt the SMB traffic inside the cluster."
  type        = bool
}

variable "bitlocker_boot_volume" {
  description = "Security: BitLocker on the OS volume."
  type        = bool
}

variable "bitlocker_data_volumes" {
  description = "Security: BitLocker on the data volumes."
  type        = bool
}

variable "wdac_enforced" {
  description = "Security: Application Control."
  type        = bool
}

variable "streaming_data_client" {
  description = "Telemetry to Microsoft."
  type        = bool
}

variable "eu_location" {
  description = "Keep the telemetry in the European Union."
  type        = bool
}

variable "episodic_data_upload" {
  description = "Upload diagnostic data when needed."
  type        = bool
}

variable "create_key_vault" {
  description = "Create the Key Vault. False uses the existing vault of that name in the resource group."
  type        = bool
}

variable "keyvault_name" {
  description = "Name of the Key Vault of the deployment."
  type        = string
}

variable "keyvault_soft_delete_retention_days" {
  description = "Soft-delete retention of the Key Vault."
  type        = number
}

variable "witness_storage_account_name" {
  description = "Name of the cloud witness storage account."
  type        = string
}

variable "storage_account_type" {
  description = "SKU of the witness storage account, for example Standard_LRS."
  type        = string

  validation {
    condition     = can(regex("^Standard_[A-Z]+$", var.storage_account_type))
    error_message = "The cloud witness needs a standard storage account, for example Standard_LRS."
  }
}

variable "hci_resource_provider_object_id" {
  description = "Object ID of the Azure Local resource provider's service principal. Empty looks it up in the directory."
  type        = string
}

variable "sbe_partner_info" {
  description = "Solution Builder Extension, as the template's sbePartnerInfo. Null sends none."
  type        = any
}

variable "deployment_user" {
  description = "Name of the deployment (LCM) user."
  type        = string
}

variable "deployment_user_password" {
  description = "Password of the deployment user."
  type        = string
  sensitive   = true
}

variable "local_admin_user" {
  description = "Name of the local administrator."
  type        = string
}

variable "local_admin_password" {
  description = "Password of the local administrator."
  type        = string
  sensitive   = true
}

variable "validate_timeout_minutes" {
  description = "How long the apply waits for the validation."
  type        = number
}

variable "deploy_timeout_minutes" {
  description = "How long the apply waits for the deployment."
  type        = number
}
