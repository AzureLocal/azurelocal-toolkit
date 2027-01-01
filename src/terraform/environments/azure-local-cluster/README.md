# Azure Local cluster

This Terraform root deploys an Azure Local instance and, when the variables ask for them, its logical networks and its Marketplace VM images. It is separate from the `azure-local` root because it uses `azuread ~> 2.50.0`, the version the Azure Verified Module for the cluster requires, while the other roots use `azuread ~> 3.0`. The ARM route (`Invoke-AzureLocalArmDeployment.ps1`) and the Bicep route in `src/bicep` deploy the same instance: use one route for an instance.

## What it deploys

The root calls the module [`modules/azure-local-cluster`](../../modules/azure-local-cluster/README.md) for the cluster and the Azure Verified Module for the logical networks. It creates Marketplace VM images with the `azurerm_stack_hci_marketplace_gallery_image` resource because the AVM index has no Terraform module for images. The logical networks and images use the custom location of the cluster, so they run after it. The pipeline and the script below deploy the cluster only: they pass no logical network and no image, because post-deployment (phase 06) creates them.

The AVM virtual machine instance module is not used. `infrastructure.yml` has no key for Azure Local VM instances.

One apply sends the validation to Azure, waits for it, and then sends the deployment. The deployment takes 2.5 to 3 hours. The Arc machines of `servers` must already be registered with Azure Arc in the resource group.

## Modules

| part | module or resource | version | status |
|---|---|---:|---|
| Cluster | `../../modules/azure-local-cluster` | In this repository | Made from `Azure/avm-res-azurestackhci-cluster/azurerm` 2.0.2, which takes at most two network intents and no Solution Builder Extension. Its README says what differs. |
| Logical networks | `Azure/avm-res-azurestackhci-logicalnetwork/azurerm` | 2.0.0 | Available |
| Marketplace VM images | `azurerm_stack_hci_marketplace_gallery_image` (`hashicorp/azurerm`) | Provider 4.81.0 checked | Resource; no AVM Terraform module in the index. Recheck each release. |
| VM instances | `Azure/avm-res-azurestackhci-virtualmachineinstance` | 2.1.1 | Available; not used because `infrastructure.yml` has no key for Azure Local VM instances. |

Terraform version constraint: `>= 1.16.0, < 2.0.0`. Provider constraints: `azurerm ~> 4.0`, `azapi ~> 2.12`, `azuread ~> 2.50.0`, `modtm ~> 0.3`, and `random ~> 3.0`.

## Inputs

| Terraform variable | infrastructure.yml key | note |
|---|---|---|
| `tenant_id` | `azure.tenant_id` | Azure tenant ID. |
| `subscription_id` | `azure.subscription_id` | Azure subscription ID. |
| `location` | `azure.location` | Azure location. |
| `resource_group_name` | `azure.resource_group` | Resource group for the deployment. |
| `tags` | `tags` | Resource tags. |
| `identity_model` | `scenario.identity` | Only `active_directory` is supported. |
| `storage_architecture` | `scenario.storage_architecture` | Only `s2d` is supported. |
| `cluster_name` | `cluster.name` | Cluster name. |
| `naming_prefix` | `cluster.naming_prefix` | Naming prefix. |
| `custom_location_name` | `azure.custom_location` | Custom location name. |
| `hci_resource_provider_object_id` | `azure.hci_resource_provider_object_id` | Object ID of the Azure Local resource provider. Empty: looked up in Entra ID. |
| `servers` | `nodes[]` | `name` is the node name, `arc_machine_name` the name of its Arc machine when that differs (after zero touch provisioning it does); the address comes from the port of `network_adapters` with role `management`, otherwise `management.ip_address`. |
| `domain_fqdn` | `identity.active_directory.domain_fqdn` | Active Directory domain FQDN. |
| `adou_path` | `identity.active_directory.ou_path` | Active Directory OU path. |
| `dns_servers` | `networking.management.dns_servers` | DNS server addresses. |
| `default_gateway` | `networking.management.gateway` | Default gateway address. |
| `subnet_mask` | `networking.management.subnet` | Dotted-decimal mask derived from IPv4 CIDR by `cluster_subnet_mask`. |
| `starting_address` | `networking.management.infrastructure_pool.start` | Starting IP address. |
| `ending_address` | `networking.management.infrastructure_pool.end` | Ending IP address. |
| `network_intents` | `networking.intents` | Any number of intents, converted by the function the ARM route uses. Exactly one carries Management, exactly one carries Storage, and a port belongs to one intent. |
| `storage_networks` | `networking.storage.networks` | Storage network configuration transformed by `cluster_storage_networks`. |
| `storage_connectivity_switchless` | `scenario.storage_connectivity` | Boolean switchless selection derived by `cluster_switchless`. |
| `storage_configuration_mode` | `storage.configuration_mode` | Maps `express`, `infra_only`, and `keep_storage` to `Express`, `InfraOnly`, and `KeepStorage`. |
| `witness_storage_account_name` | `cluster.witness.storage_account` | Name for the Cloud witness storage account. |
| `keyvault_name` | `cluster.key_vault.name` | Key Vault name passed to the cluster module. |
| `create_key_vault` | `cluster.key_vault.create_new` | Whether to create a Key Vault. |
| `deployment_user` | `identity.active_directory.lcm_user.username` | Active Directory deployment user. |
| `local_admin_user` | `identity.local_admin.username` | Local administrator user. |
| `credentials_key_vault_resource_group_name` | `key_vaults[purpose=management].resource_group` | Resource group assumed for both password Key Vaults. |
| `deployment_user_password_key_vault_name` | `identity.active_directory.lcm_user.password` | Key Vault name parsed from the `keyvault://` reference by the generator. |
| `deployment_user_password_secret_name` | `identity.active_directory.lcm_user.password` | Secret name parsed from the `keyvault://` reference by the generator. |
| `local_admin_password_key_vault_name` | `identity.local_admin.password` | Key Vault name parsed from the `keyvault://` reference by the generator. |
| `local_admin_password_secret_name` | `identity.local_admin.password` | Secret name parsed from the `keyvault://` reference by the generator. |
| `logical_networks` | `networking.logical_networks` | Logical network definitions. |
| `vm_images` | `storage.vm_images` | Marketplace VM image definitions. |
| `image_hyperv_generation` | None; code setting | Defaults to `V2`. |
| `drift_control_enforced`, `credential_guard_enforced`, `smb_signing_enforced`, `smb_cluster_encryption`, `bitlocker_boot_volume`, `bitlocker_data_volumes`, `wdac_enforced` | `security.drift_control`, `.credential_guard`, `.smb_signing`, `.smb_cluster_encryption`, `.bitlocker_boot_volume`, `.bitlocker_data_volumes`, `.wdac` | Security settings of the deployment. |
| `streaming_data_client`, `eu_location`, `episodic_data_upload` | `security.telemetry.streaming_data`, `.eu_location`, `.episodic_data_upload` | Diagnostic data settings of the deployment. |
| `keyvault_soft_delete_retention_days` | `cluster.key_vault.soft_delete_retention_days` | Retention of the cluster vault. |
| `storage_account_type` | `cluster.diagnostics.storage_account_type` | Type of the witness storage account, the same parameter as in the template. |
| `validate_timeout_minutes`, `deploy_timeout_minutes` | `deployment.validate_timeout_minutes`, `deployment.deploy_timeout_minutes` | How long the apply waits for each of the two. |
| `sbe_partner_info` | `hardware.sbe` | The Solution Builder Extension, as the template's `sbePartnerInfo`. Written by `Invoke-AzureLocalTerraformDeployment.ps1`. |
| `deployment_user_password_key_vault_id`, `local_admin_password_key_vault_id` | `key_vaults[]` | Resource IDs of the password vaults, for a vault in another subscription or resource group. Written by the script; without them the vault is looked up by name. |

## Identity and storage choices

| choice | variable and infrastructure.yml key | supported | details |
|---|---|---|---|
| Identity: Active Directory or local identity | `identity_model` (`scenario.identity`) | Active Directory: yes. Local identity: no. | The module deploys Microsoft's template `create-cluster`, which needs a domain. Validation rejects `local_identity`. Use the ARM route. |
| Storage: S2D or SAN | `storage_architecture` (`scenario.storage_architecture`) | S2D: yes. SAN and hybrid: no. | S2D supports `Express`, `InfraOnly`, or `KeepStorage` configuration modes and switchless or switched storage connectivity. Validation rejects `san` and `hybrid`. Use the ARM route. |

Storage IP addresses are automatic. The module creates a cloud witness and its storage account. Fixed storage addresses, a file share witness, no witness, DHCP on the infrastructure network and partner credentials of the Solution Builder Extension are not supported: the script refuses such a design and names the ARM route.

## Secrets and sign-in

The deployment user password and local administrator password are read at plan or apply time using `data.azurerm_key_vault_secret`. Their Key Vault names and secret names come from the `keyvault://` references in `infrastructure.yml`. Passwords are not written to a variable file or an output. They are in the Terraform state and in a saved plan file, and so is the key of the witness storage account: see [State](#state).

Every provider sets `use_oidc = true`. The backend uses Entra ID authentication with `use_azuread_auth` and `use_oidc`. The configuration uses no client secret, access key, or SAS token.

## State

The state is in the storage account of `devops.state` (`storage_account`, `resource_group`, `container`), as the blob `azure-local-cluster-<cluster.name>.tfstate`, one for each cluster. The account must exist before the first deployment: `src/terraform/backend` creates it. The identity that deploys needs Storage Blob Data Contributor on the container ([Store Terraform state in Azure Storage](https://learn.microsoft.com/azure/developer/terraform/store-state-in-azure-storage)). The state holds the two passwords and the witness key, so give access to nobody else. Mode Plan of the script does not read the state and needs no storage account.

## Run

Run the script. It is what the pipeline `pipelines/github-actions/terraform-cluster-deployment.yml` runs, and `deploy-cluster.yml` when `deployment_engine` is `terraform`:

```powershell
$script = 'scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Invoke-AzureLocalTerraformDeployment.ps1'
pwsh $script -InfrastructureFile ./infrastructure.yml -OsConfigurationReport <report> -HandoffFile <ztp handoff> -WorkDirectory <folder outside the repo>
pwsh $script -InfrastructureFile ./infrastructure.yml -OsConfigurationReport <report> -HandoffFile <ztp handoff> -WorkDirectory <folder outside the repo> -Mode Deploy
```

The first command (mode Plan) makes the checks of the ARM route, writes `terraform.tfvars.json` and validates the configuration; it changes nothing. The second makes the checks again, plans with the state and applies. It takes the values from the parameters of the ARM route, so the port names are the names Windows reports and the Arc machines are the ones of the handoff. It refuses a plan that deletes something. After a deployment that failed, read the failing step, then add `-Resume`: the validation is not repeated.

The variable files of `New-IacVariableFiles.ps1` alone are not enough to deploy: they hold the port names of the file, no Solution Builder Extension, and the logical networks and images.

## Offline tests

These commands do not require Azure sign-in:

```powershell
terraform fmt -check
terraform init -backend=false
terraform validate
terraform test
```

`terraform test` runs `tests/cluster.tftest.hcl` with mocked `azurerm`, `azapi`, `azuread`, `modtm`, and `random` providers. It has 12 runs and does not sign in.

The Pester tests in `tests/terraform` run formatting and validation for every root. `tests/terraform/AzureLocalCluster.Tests.ps1` runs `terraform test` for the root and the module, and `tests/terraform/TerraformDeploymentScript.Tests.ps1` tests the script.

## Limits and unverified items

- Nothing in this root has been applied to Azure. Only `fmt`, `validate`, and mocked `terraform test` have been run.
- Not verified: how Azure reports a failed validation to the provider, the second validation after a failed one, `-Resume`, the renewal of the sign-in during a three-hour apply, and the edge device request after zero touch provisioning.
- The diagnostic storage account and the diagnostic setting of the Key Vault, which the ARM template creates, are not created.
- The Arc machines of `servers` must already be registered with Azure Arc in the resource group of the cluster.
- It is unverified whether every Azure Local Marketplace image is Hyper-V generation 2. `image_hyperv_generation` is a code setting; the Learn table lists the `gensecond` SKUs.
- The module sets `enable_rbac_authorization`, which `azurerm` 4.81 reports as deprecated. This is a warning only.

Learn pages:

- [Deploy Azure Local via Azure Resource Manager deployment template](https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template)
- [Create logical networks for Azure Local VMs enabled by Azure Arc](https://learn.microsoft.com/azure/azure-local/manage/create-logical-networks)
- [Create Azure Local VM image using Azure Marketplace images](https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-image-azure-marketplace)
