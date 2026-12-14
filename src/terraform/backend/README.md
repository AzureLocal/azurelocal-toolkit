# backend

Bootstrap of the remote state: resource group, storage account and blob container for the state files.

## Guide task covered

- `01-cicd-infra` phase 01 task 05 (configure variables: `devops.state`). PowerShell equivalent: `scripts/deploy/01-cicd-infra/phase-01-cicd-setup`.

## Providers

azapi `~> 2.12` (the Azure Verified Modules for the resource group and the storage account use AzAPI), Terraform `>= 1.16.0, < 2.0.0`. This folder is a root: its `azapi` provider signs in by OpenID Connect or the Azure CLI session (`use_oidc = true`). There is no client secret and no storage key. See [Moving an existing backend bootstrap](../README.md#moving-an-existing-backend-bootstrap) before you run it over an existing bootstrap.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `subscription_id` | `string` | yes | Azure subscription ID for the Terraform state storage account (devops.state.subscription_id, else azure.subscription_id). |
| `location` | `string` | yes | Azure region for the state storage resources (azure.location). |
| `resource_group_name` | `string` | yes | Resource group that holds the state storage account (devops.state.resource_group). |
| `storage_account_name` | `string` | yes | Name of the state storage account, 3 to 24 lowercase letters and digits (devops.state.storage_account). |
| `container_name` | `string` | yes | Blob container that holds the state files (devops.state.container). |
| `tags` | `map(string)` | no | Tags for the state resources (tags). |
| `state_tags` | `map(string)` | no | Tags this code adds to the state resources, on top of tags. |
| `account_tier` | `string` | no | Performance tier of the state storage account. Standard: a general-purpose v2 account; Premium needs another account kind and LRS or ZRS (Microsoft Learn: Storage account overview). |
| `replication_type` | `string` | yes | Redundancy of the state storage account: LRS, ZRS, GRS, RAGRS, GZRS or RAGZRS (devops.state.replication_type). |
| `public_network_access_enabled` | `bool` | no | Public network access of the state storage account (devops.state.public_network_access). False: private endpoints only, and allowed_ip_ranges must be empty. |
| `versioning_enabled` | `bool` | yes | Blob versioning of the state storage account (devops.state.versioning). |
| `blob_soft_delete_retention_days` | `number` | yes | Days a deleted state blob stays recoverable, 1 to 365 (devops.state.blob_soft_delete_days). |
| `container_soft_delete_retention_days` | `number` | yes | Days a deleted state container stays recoverable, 1 to 365 (devops.state.container_soft_delete_days). |
| `network_bypass` | `list(string)` | yes | Traffic that passes the network rules of the state storage account: AzureServices, Logging, Metrics or None (devops.state.network_bypass). |
| `allowed_ip_ranges` | `list(string)` | no | Public IP addresses or CIDR ranges allowed to reach the state storage account (devops.state.allowed_ip_ranges). Needs public_network_access_enabled. |

## Outputs

| Name | Description |
|---|---|
| `resource_group_name` | Name of the resource group containing the state storage. |
| `storage_account_name` | Name of the storage account for Terraform state. |
| `container_name` | Name of the blob container for state files. |
| `backend_config` | Backend settings for terraform init -backend-config. New-IacVariableFiles.ps1 writes the same values to backend.hcl from devops.state. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```powershell
# terraform.tfvars.json is written by New-IacVariableFiles.ps1 from devops.state.
terraform init
terraform apply -var-file=terraform.tfvars.json   # document only: run it yourself after reading the plan
```

## Notes

Run it once. Access to the state is by Microsoft Entra ID and role assignment (Storage Blob Data Contributor); there is no key and no SAS token. The state of this bootstrap itself is local.
