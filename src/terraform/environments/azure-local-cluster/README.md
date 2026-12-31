# Azure Local cluster

This Terraform root deploys an Azure Local instance, its logical networks and its Marketplace VM images using Azure Verified Modules where available. It is separate from the `azure-local` root because the cluster module requires `azuread ~> 2.50.0`, while the other roots use `azuread ~> 3.0`. The Bicep route in `src/bicep` remains a second route; do not run both routes for the same instance.

## What it deploys

The root calls the Azure Verified Module for the Azure Local cluster and the module for its logical networks. It creates Marketplace VM images with the `azurerm_stack_hci_marketplace_gallery_image` resource because the AVM index has no Terraform module for images. The logical networks and images use the cluster module's custom location output, so they run after the cluster.

The AVM virtual machine instance module is not used. `infrastructure.yml` has no key for Azure Local VM instances.

One apply runs Validate and then Deploy inside the cluster module. Deployment takes hours. The Arc machines named in `servers` must already be registered with Azure Arc in the resource group.

## Modules

| part | module or resource | version | status |
|---|---|---:|---|
| Cluster | `Azure/avm-res-azurestackhci-cluster/azurerm` | 2.0.2 | Available |
| Logical networks | `Azure/avm-res-azurestackhci-logicalnetwork/azurerm` | 2.0.0 | Available |
| Marketplace VM images | `azurerm_stack_hci_marketplace_gallery_image` (`hashicorp/azurerm`) | Provider 4.81.0 checked | Resource; no AVM Terraform module in the index. Recheck each release. |
| VM instances | `Azure/avm-res-azurestackhci-virtualmachineinstance` | 2.1.1 | Available; not used because `infrastructure.yml` has no key for Azure Local VM instances. |

Terraform version constraint: `>= 1.16.0, < 2.0.0`. Provider constraints: `azurerm ~> 4.0`, `azapi ~> 2.12`, `azuread ~> 2.50.0`, `modtm ~> 0.3`, and `random ~> 3.0`. The `azuread` constraint is required by the cluster module. The other roots use `azuread ~> 3.0`.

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
| `hci_resource_provider_object_id` | `azure.hci_resource_provider_object_id` | Azure Local resource provider object ID. |
| `servers` | `nodes[]` | Builds `cluster_servers`: name from `arc_machine_name`, otherwise `name`; address from the port of `network_adapters` with role `management`, otherwise `management.ip_address`. |
| `domain_fqdn` | `identity.active_directory.domain_fqdn` | Active Directory domain FQDN. |
| `adou_path` | `identity.active_directory.ou_path` | Active Directory OU path. |
| `dns_servers` | `networking.management.dns_servers` | DNS server addresses. |
| `default_gateway` | `networking.management.gateway` | Default gateway address. |
| `subnet_mask` | `networking.management.subnet` | Dotted-decimal mask derived from IPv4 CIDR by `cluster_subnet_mask`. |
| `starting_address` | `networking.management.infrastructure_pool.start` | Starting IP address. |
| `ending_address` | `networking.management.infrastructure_pool.end` | Ending IP address. |
| `network_intents` | `networking.intents` | One or two intents transformed by `cluster_intents`; exactly one must contain Management. |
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

## Identity and storage choices

| choice | variable and infrastructure.yml key | supported | details |
|---|---|---|---|
| Identity: Active Directory or local identity | `identity_model` (`scenario.identity`) | Active Directory: yes. Local identity: no. | The cluster module 2.0.2 requires `domain_fqdn`, `adou_path`, and an AD deployment user. It has no identity provider input. Validation rejects `local_identity` with an explanation. Local identity needs another route, such as the toolkit's PowerShell/ARM route. |
| Storage: S2D or SAN | `storage_architecture` (`scenario.storage_architecture`) | S2D: yes. SAN and hybrid: no. | S2D supports `Express`, `InfraOnly`, or `KeepStorage` configuration modes and switchless or switched storage connectivity. Validation rejects SAN and hybrid because module 2.0.2 has no SAN input. |

The module builds either one converged network intent or a Management+Compute intent and a Storage intent. Three separate intents are not supported: validation refuses them before anything is planned, and such a design is deployed with the ARM template route (`pipelines/github-actions/arm-deployment.yml`). Storage IP addresses are automatic because the module sets `enableStorageAutoIp`.

The module supports a Cloud witness and creates the witness storage account named by `witness_storage_account_name`. File share witness and no witness are not exposed.

## Secrets and sign-in

The deployment user password and local administrator password are read at plan or apply time using `data.azurerm_key_vault_secret`. Their Key Vault names and secret names come from the `keyvault://` references in `infrastructure.yml`. Both vaults are assumed to be in the provider's subscription and in the resource group named by `credentials_key_vault_resource_group_name`. Passwords are not written to a variable file or an output.

The module requires `service_principal_id` and `service_principal_secret` inputs and has no defaults for them. The root passes empty strings. No client secret is used.

Every provider sets `use_oidc = true`. The backend uses Entra ID authentication with `use_azuread_auth` and `use_oidc`. The configuration uses no client secret, access key, or SAS token.

## Run

Run these commands from this root. Generate the variable files outside the repository. The generator skips this target unless `infrastructure.yml` contains `networking.intents`.

```powershell
pwsh config/variables/scripts/New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory <folder outside the repo> -Target AzureLocalCluster
terraform init -backend-config=<folder>\terraform\azure-local-cluster\backend.hcl
terraform plan -var-file=<folder>\terraform\azure-local-cluster\terraform.tfvars.json -out=tfplan
```

Read the plan before applying it:

```powershell
terraform apply tfplan
```

The backend state file is `azure-local-cluster.tfstate`. It is a separate state file for this root.

## Offline tests

These commands do not require Azure sign-in:

```powershell
terraform fmt -check
terraform init -backend=false
terraform validate
terraform test
```

`terraform test` runs `tests/cluster.tftest.hcl` with mocked `azurerm`, `azapi`, `azuread`, `modtm`, and `random` providers. It has 10 runs and does not sign in.

The Pester tests in `tests/terraform` run formatting and validation for every root. `tests/terraform/AzureLocalCluster.Tests.ps1` runs `terraform test`.

## Limits and unverified items

- `active_directory` identity and S2D storage are the supported choices. Local identity, SAN, and hybrid storage are rejected by validation.
- Network intents must be either one converged intent containing Management, Compute and Storage, or a Management+Compute intent plus a Storage-only intent. Separate Management and Compute+Storage intents in the infrastructure file are rejected. Storage IP addresses are automatic.
- The passwords read from Key Vault are part of the Terraform state; keep the state container private, encrypted and limited by RBAC (the backend uses Entra ID authentication, no access keys).
- The Arc machines named in `servers` must already be registered with Azure Arc in the resource group.
- Nothing in this root has been applied to Azure. Only `fmt`, `validate`, and mocked `terraform test` have been run.
- It is unverified whether Azure accepts the `DefaultARBApplication` Key Vault secret written by the module from the empty service principal inputs (base64 of `:`). The module has no switch to skip it.
- It is unverified whether every Azure Local Marketplace image is Hyper-V generation 2. `image_hyperv_generation` is a code setting; the Learn table lists the `gensecond` SKUs.
- It is unverified whether the resource provider role assignment is needed. `create_hci_rp_role_assignments` is left at the module default (`false`), and the Azure Local resource provider object ID is passed in.
- The module is pinned at 2.0.2 and wants `enable_rbac_authorization`, which `azurerm` 4.81 reports as deprecated. This is a warning only.
- A real deployment has never been run.

Learn pages:

- [Deploy Azure Local via Azure Resource Manager deployment template](https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template)
- [Create logical networks for Azure Local VMs enabled by Azure Arc](https://learn.microsoft.com/azure/azure-local/manage/create-logical-networks)
- [Create Azure Local VM image using Azure Marketplace images](https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-image-azure-marketplace)
