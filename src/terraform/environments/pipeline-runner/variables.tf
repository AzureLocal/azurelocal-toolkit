variable "subscription_id" {
  description = "Azure subscription GUID for provider authentication."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$", var.subscription_id))
    error_message = "subscription_id must be a GUID."
  }
}

variable "tenant_id" {
  description = "Microsoft Entra tenant GUID for provider authentication."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$", var.tenant_id))
    error_message = "tenant_id must be a GUID."
  }
}

variable "location" {
  description = "Azure region for new resources."
  type        = string

  validation {
    condition     = length(trimspace(var.location)) > 0
    error_message = "location must not be empty."
  }
}

variable "resource_group_name" {
  description = "Resource group containing the runner resources."
  type        = string

  validation {
    condition     = length(trimspace(var.resource_group_name)) > 0
    error_message = "resource_group_name must not be empty."
  }
}

variable "create_resource_group" {
  description = "Create the resource group instead of referencing an existing one."
  type        = bool
}

variable "name_prefix" {
  description = "Short prefix for the VM and network resource names."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,18}[a-z0-9]$", var.name_prefix))
    error_message = "name_prefix must be 3 to 20 lowercase letters, digits, or hyphens, beginning with a letter and ending with a letter or digit."
  }
}

variable "managed_identity_name" {
  description = "Name of the user-assigned managed identity."
  type        = string

  validation {
    condition     = length(trimspace(var.managed_identity_name)) > 0
    error_message = "managed_identity_name must not be empty."
  }
}

variable "vm_size" {
  description = "Azure VM size for the Linux runner."
  type        = string
  default     = "Standard_D4s_v5"

  validation {
    condition     = can(regex("^Standard_[A-Za-z0-9_]+$", var.vm_size))
    error_message = "vm_size must be an Azure Standard_* VM size."
  }
}

variable "admin_username" {
  description = "Local VM administrator and runner service username."
  type        = string
  default     = "azlrunner"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]{0,31}$", var.admin_username))
    error_message = "admin_username must be a lowercase Linux username."
  }
}

variable "admin_ssh_public_key" {
  description = "SSH public key for the VM administrator; provide only the public key."
  type        = string

  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) [A-Za-z0-9+/=]+( .*)?$", var.admin_ssh_public_key))
    error_message = "admin_ssh_public_key must be an SSH public key."
  }
}

variable "github_repository" {
  description = "Repository whose environment-scoped GitHub OIDC tokens the UAMI trusts, in owner/name form."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must have the form owner/name."
  }
}

variable "github_environments" {
  description = "Nonempty list of GitHub environment names permitted to request a federated token."
  type        = list(string)

  validation {
    condition     = length(var.github_environments) > 0 && length(distinct(var.github_environments)) == length(var.github_environments) && alltrue([for name in var.github_environments : length(trimspace(name)) > 0])
    error_message = "github_environments must contain distinct, nonempty names."
  }
}

variable "federated_issuer" {
  description = "Issuer of GitHub Actions OIDC tokens."
  type        = string
  default     = "https://token.actions.githubusercontent.com"
}

variable "federated_audience" {
  description = "Audience accepted by the UAMI federated credentials."
  type        = string
  default     = "api://AzureADTokenExchange"
}

variable "key_vault_id" {
  description = "Existing registration-credential Key Vault resource ID. The UAMI receives Key Vault Secrets User at this scope."
  type        = string

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.KeyVault/vaults/[^/]+$", var.key_vault_id))
    error_message = "key_vault_id must be a Key Vault ARM resource ID."
  }
}

variable "registration_secret_name" {
  description = "Name of the existing Key Vault secret containing a GitHub registration credential; its value is fetched only at VM bootstrap."
  type        = string
  default     = "github-runner-registration-credential"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]{1,127}$", var.registration_secret_name))
    error_message = "registration_secret_name must be a valid Key Vault secret name."
  }
}

variable "create_network" {
  description = "Create a VNet and subnet. When false, provide subnet_id for an existing subnet with an appropriate NSG."
  type        = bool
  default     = false
}

variable "subnet_id" {
  description = "Existing subnet ARM resource ID, required when create_network is false."
  type        = string
  default     = ""

  validation {
    condition     = var.create_network || can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.subnet_id))
    error_message = "subnet_id must be an existing subnet ARM resource ID when create_network is false."
  }
}

variable "network_address_space" {
  description = "VNet address prefixes, required when create_network is true."
  type        = list(string)
  default     = []

  validation {
    condition     = !var.create_network || (length(var.network_address_space) > 0 && alltrue([for cidr in var.network_address_space : can(cidrhost(cidr, 0))]))
    error_message = "Provide valid network_address_space CIDRs when creating the network."
  }
}

variable "subnet_address_prefixes" {
  description = "Runner subnet address prefixes, required when create_network is true."
  type        = list(string)
  default     = []

  validation {
    condition     = !var.create_network || (length(var.subnet_address_prefixes) > 0 && alltrue([for cidr in var.subnet_address_prefixes : can(cidrhost(cidr, 0))]))
    error_message = "Provide valid subnet_address_prefixes CIDRs when creating the network."
  }
}

variable "runner_labels" {
  description = "Labels assigned to the GitHub Actions runner."
  type        = list(string)
  default     = ["azl", "linux"]

  validation {
    condition     = length(var.runner_labels) > 0 && alltrue([for label in var.runner_labels : can(regex("^[A-Za-z0-9_-]+$", label))])
    error_message = "runner_labels must contain at least one label using letters, digits, underscores, or hyphens."
  }
}

variable "tags" {
  description = "Tags for resources created by this module."
  type        = map(string)
  default     = {}
}

variable "role_assignments" {
  description = "Additional UAMI assignments. Specify only the Azure Local deployment scopes and roles this runner needs; no broad role is granted by default."
  type = list(object({
    scope                = string
    role_definition_name = string
  }))
  default = []

  validation {
    condition     = alltrue([for assignment in var.role_assignments : length(trimspace(assignment.scope)) > 0 && length(trimspace(assignment.role_definition_name)) > 0])
    error_message = "Each role assignment needs a nonempty scope and role_definition_name."
  }
}

variable "extra_outbound_cidrs" {
  description = "Additional destination CIDRs permitted for outbound HTTPS only; use only where required."
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.extra_outbound_cidrs) <= 100 && alltrue([for cidr in var.extra_outbound_cidrs : can(cidrhost(cidr, 0))])
    error_message = "Provide at most 100 valid extra outbound CIDRs."
  }
}

variable "runner_version" {
  description = "Pinned GitHub Actions runner release version."
  type        = string
  default     = "2.329.0"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.runner_version))
    error_message = "runner_version must be a numeric release version."
  }
}

variable "runner_sha256" {
  description = "SHA-256 of the pinned Linux x64 runner archive. The default empty string deliberately makes bootstrap refuse to run; verify and supply the release checksum."
  type        = string
  default     = ""

  validation {
    condition     = var.runner_sha256 == "" || can(regex("^[0-9a-fA-F]{64}$", var.runner_sha256))
    error_message = "runner_sha256 must be empty or exactly 64 hexadecimal characters."
  }
}

variable "terraform_version" {
  description = "Terraform version installed on the runner."
  type        = string
  default     = "1.17.2"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.terraform_version))
    error_message = "terraform_version must be an x.y.z version string."
  }
}

variable "ansible_core_version" {
  description = "Ansible Core version installed on the runner."
  type        = string
  default     = "2.18.6"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.ansible_core_version))
    error_message = "ansible_core_version must be an x.y.z version string."
  }
}

variable "azure_collection_version" {
  description = "Azure collection version installed on the runner."
  type        = string
  default     = "3.8.0"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.azure_collection_version))
    error_message = "azure_collection_version must be an x.y.z version string."
  }
}

variable "az_module_version" {
  description = "Az PowerShell module version installed on the runner."
  type        = string
  default     = "14.0.0"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.az_module_version))
    error_message = "az_module_version must be an x.y.z version string."
  }
}

variable "powershell_yaml_version" {
  description = "PowerShell YAML module version installed on the runner."
  type        = string
  default     = "0.4.12"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.powershell_yaml_version))
    error_message = "powershell_yaml_version must be an x.y.z version string."
  }
}
