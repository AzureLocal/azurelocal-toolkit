# compute

Management VM shells (domain controller, jump box, Windows Admin Center, syslog) in the hub network.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 04 task 11 (deploy management VMs). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-11-deploy-management-vms`. Guest configuration is Ansible or PowerShell (phase 04 `03-vm-configuration`).

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `management_vms` | `map(...)` | yes | Map of management VMs to deploy (landing_zone.virtual_machines of infrastructure.yml), each with its own keys. |
| `location` | `string` | yes | Azure region. |
| `admin_password` | `string` | yes | Local admin password for VMs. Resolve from Key Vault at runtime. (sensitive) |
| `key_vault_id` | `string` | no | Key Vault that holds the administrator password under the secret each VM names (landing_zone.virtual_machines[].admin_password). |
| `nic_name_prefix` | `string` | no | Prefix of the name of each VM network interface; the VM name follows it. |
| `ip_configuration_name` | `string` | no | Name of the IP configuration of each VM network interface. |
| `os_disk_name_prefix` | `string` | no | Prefix of the name of each VM OS disk; the VM name follows it. |
| `identity_type` | `string` | no | Managed identity of each VM: a system-assigned identity, which the Arc and monitoring agents use. |
| `boot_diagnostics_enabled` | `bool` | no | Boot diagnostics with a managed storage account on each VM. |
| `role_tag_name` | `string` | no | Name of the tag that carries landing_zone.virtual_machines[].role. |
| `secret_content_type` | `string` | no | Content type of the administrator password secret in Key Vault. |
| `tags` | `map(string)` | no | Tags to apply to all compute resources. |

## Outputs

| Name | Description |
|---|---|
| `vm_ids` | Map of VM key to VM resource ID. |
| `vm_private_ips` | Map of VM key to private IP address. |
| `vm_identity_principal_ids` | Map of VM key to system-assigned managed identity principal ID. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "compute" {
  source = "../../modules/compute"

  management_vms = {
    jumpbox = {
      vm_name = "vm-jump-001", hostname = "jump001", private_ip = "198.51.100.10", vm_size = "Standard_D2s_v5"
      subnet_id = "<subnet id from the networking module>", resource_group = "rg-hub-001"
      admin_username = "azadmin", windows_server_sku = "2025-datacenter-azure-edition", image_version = "latest"
      os_disk_size_gb = 128, os_disk_type = "Premium_LRS", os_disk_caching = "ReadWrite", role = "jumpbox"
      # ... the other required attributes: see variables.tf
    }
  }
  location       = "eastus"
  admin_password = var.vm_admin_password # supply with TF_VAR_vm_admin_password
  key_vault_id   = "<key vault id from the identity module>"
}
```

## Notes

The admin password is a secret: supply it with `TF_VAR_vm_admin_password`. The module stores it in the platform Key Vault.
