# Terraform for Azure Local

Terraform modules that build the Azure foundation for an Azure Local instance: management groups, networking, identity, monitoring, security and management VMs. They are an alternative route to the PowerShell scripts in `scripts/deploy` for the same tasks. Do not run both routes for the same resource.

The values come from `infrastructure.yml`. The code has no values of its own for the facts of an environment (names, subscriptions, addresses). The registry says, for every variable, which key it comes from.

## Quick start

```powershell
# 1. Write the variable files from infrastructure.yml. Keep the output folder out of the repository.
pwsh config/variables/scripts/New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory D:\work\iac

# 2. Bootstrap the remote state (the names come from devops.state).
cd src/terraform/backend
terraform init
terraform apply -var-file=D:\work\iac\terraform\backend\terraform.tfvars.json

# 3. Deploy the Azure foundation.
cd ../environments/azure-local
terraform init -backend-config=D:\work\iac\terraform\azure-local\backend.hcl
terraform plan -var-file=D:\work\iac\terraform\azure-local\terraform.tfvars.json -out=tfplan
terraform apply tfplan
```

Every value comes from `infrastructure.yml` (a key the file leaves out gets its registry default); a variable with a default is a setting of the code (class c in the registry). Add no `.tfvars` file of your own: a later `-var-file` overrides the generated values. A secret is never in a file. The generator writes `not-written.txt` next to the variable file and names the environment variable that supplies each one:

```powershell
$env:TF_VAR_vm_admin_password = '<resolve landing_zone.virtual_machines[].admin_password>'
$env:TF_VAR_vpn_shared_key    = '<resolve landing_zone.connectivity.vpn_gateway.site_to_site[0].shared_key>'
```

Run `terraform plan` yourself and read it before `apply`. The repository's tests (`tests/terraform`) run only `terraform fmt -check`, `init -backend=false` and `validate`: never `plan` or `apply`, and no sign-in. The full guide is [`docs/terraform.md`](../../docs/terraform.md); every module has its own README.

## Where each variable comes from

Every variable declared in a `variables.tf` here is registered in `config/variables/schema/master-registry.yaml` (`tools.terraform.variables`, and `tools.cicd_infra.terraform_variables` for the runners) with its class, source, `infrastructure_key`, `form` and `target`. See [Terraform and Ansible variable files](../../config/variables/docs/infrastructure-file.md#terraform-and-ansible-variable-files-schema-5617). A test fails when a variable is declared and not registered, or registered and not declared.

## Structure

```
src/terraform/
├── backend/                    # State storage bootstrap (devops.state)
├── modules/
│   ├── landing-zone/           # Management groups, resource groups
│   ├── resource-providers/     # Resource provider registration
│   ├── cost-budgets/           # Cost Management budgets
│   ├── entra-identity/         # Deployment service principal (federated credential), Entra security groups
│   ├── arc-gateway/            # Azure Arc gateway (azapi)
│   ├── networking/             # VNet, subnets, NSGs, VPN gateway, Bastion, NAT gateway
│   ├── identity/               # Key Vaults, role assignments, managed identities
│   ├── monitoring/             # Log Analytics workspace and action group
│   ├── security/               # Defender for Cloud security contact, Azure Policy
│   ├── compute/                # Management VMs
│   ├── cicd-runner/            # Self-hosted CI/CD runners (Linux, Windows, ZTP)
│   └── azure-local-cluster/    # Azure Local instance (made from the AVM cluster module 2.0.2)
└── environments/
    ├── azure-local/            # Root module that calls the modules above
    ├── azure-local-cluster/    # Azure Local instance, logical networks, VM images (own root)
    └── cicd-infra/             # CI/CD runners (task 06 of automation / 01-cicd-infra)
```

## Modules

### landing-zone
The fixed Azure landing zone hierarchy (root, platform with identity, connectivity, management and security, and landing zones) and the resource groups. The group names come from `landing_zone.management_groups[]`: the `role` of each group says which part of the hierarchy it is.

### networking
The hub VNet with its subnets, NSGs and their rules, a NAT gateway, a VPN gateway with its site-to-site connection and Azure Bastion. The gateway and Bastion subnets use the keys `gateway` and `bastion`.

### identity
The platform Key Vault and, when named, the Azure Local cluster Key Vault; role assignments of the deployment identity; user-assigned managed identities.

### monitoring
The Log Analytics workspace and the action group with an email receiver for each notification address. It creates no alert rule, no data collection endpoint and no data collection rule: Azure Monitor work in this toolkit is the workspace, the data collection endpoint, the Azure Monitor Agent extension and the Azure Local Insights association, and the PowerShell scripts do the last three.

### security
The Microsoft Defender for Cloud security contact and Azure Policy assignments. It turns on no paid Defender plan.

### compute
Management VM shells. Guest configuration is done by Ansible or PowerShell. The admin password goes to the platform Key Vault.

### resource-providers, cost-budgets, entra-identity, arc-gateway
Added for the guide tasks that had a PowerShell script and no Terraform. Each has a README with inputs, outputs and an example. No root passes them values yet: their variables are not in the registry. See [`docs/terraform.md`](../../docs/terraform.md).

### cicd-runner
Self-hosted runners for GitHub Actions, GitLab CI/CD or Azure Pipelines. See [`modules/cicd-runner`](modules/cicd-runner) and [`environments/cicd-infra`](environments/cicd-infra).

## Providers and sign-in

Every provider block sets `use_oidc = true` (OpenID Connect in a pipeline, the Azure CLI session on a workstation) and every `backend "azurerm"` block sets `use_azuread_auth = true` and `use_oidc = true`. There is no client secret, access key or SAS token anywhere; a test fails if one appears.

Each module declares its providers in its own `required_providers` block. The provider versions are not variables: Terraform does not allow that.

## Source of each file: Microsoft Learn and Azure Verified Modules

Every unit here is built from Microsoft's standard for Azure Local and uses Azure Verified Modules (AVM) where an Available module fits. The header of each `main.tf` (or `providers.tf`) names the Microsoft Learn page it follows and the AVM registry module it uses, or says why none is used. A module that is Proposed or Orphaned in the AVM index stays a raw resource, with the reason and "recheck each release" in its header:

| Part | Module or resource | Status |
|---|---|---|
| Resource groups, role assignments, managed identities, NSGs, NAT gateway, virtual network, Bastion, Log Analytics workspace, action group, virtual machines | AVM (see each module's header) | Available, pinned to an exact version |
| State storage account, blob container, network rules (`backend/`) | `avm-res-storage-storageaccount` 0.11.0 and `avm-res-resources-resourcegroup` 0.5.0 | Available |
| Public IPs and local network gateway (`modules/networking`) | `avm-res-network-publicipaddress` 0.3.0 and `avm-res-network-localnetworkgateway` 0.3.0 | Available |
| VPN gateway and site-to-site connection | raw `azurerm_virtual_network_gateway` and `azurerm_virtual_network_gateway_connection` | `avm-res-network-virtualnetworkgateway` is Proposed: recheck each release |
| Key Vaults | raw `azurerm_key_vault` | `avm-res-keyvault-vault` is Orphaned: recheck each release |
| Cost budgets, Arc gateway, management groups | raw resources | `avm-res-consumption-budget` and `avm-res-management-managementgroup` are Proposed; no Terraform module for `Microsoft.HybridCompute/gateways` |
| Runners (`modules/cicd-runner`) | raw `azurerm` resources | AVM modules exist, the swap is not clean: the header of `modules/cicd-runner/main.tf` lists what blocks it |

## Version constraints

All units use the same constraints, so a root and its modules never disagree:

| Setting | Constraint | Why |
|---|---|---|
| `required_version` | `>= 1.16.0, < 2.0.0` | The highest floor of the pinned AVM modules: virtual machine 0.22.1 and Log Analytics workspace 0.7.0 need 1.16 (the others need 1.7 to 1.11). |
| `azapi` | `~> 2.12` | Every pinned AVM module requires `~> 2.12`. |
| `azurerm` | `~> 4.0` | The AVM modules that use it need 4.0 to 4.60 or later within 4.x. |
| `azuread` | `~> 3.0` | The `identity` and `entra-identity` modules and the `azure-local` root. See "Azure Local cluster, logical networks and VM images" for the conflict with the AVM cluster module. The `azure-local-cluster` root uses `~> 2.50.0` because the AVM cluster module requires it. |
| `random` | `~> 3.0` | |

A change to one of these goes into every unit in the same commit.

## Moving an existing backend bootstrap

Before this change `backend/` made the resource group, storage account, container and network rules with `azurerm` resources. It now uses AVM modules, which create the same Azure resources with the AzAPI provider. The resource types differ, so Terraform cannot move the old local state to the new addresses: do not run `apply` in `backend/` over a bootstrap that already exists, because the plan replaces the state storage account. For a bootstrap that exists, keep it as it is (the remote state of the other roots lives in it), or run `terraform import` for the four new addresses against a fresh local state and read the plan before you apply. The module also turns shared key access off (the roots sign in by Entra ID, `use_azuread_auth = true`), which the old code left at the Azure default.

## Azure Local cluster, logical networks and VM images

The owner decided that Terraform deploys the Azure Local instance, its logical networks and VM images with Azure Verified Modules only, in its own root `environments/azure-local-cluster`. The Bicep code in `src/bicep` stays a second route: do not run both routes for the same instance. The table below records the options that were checked.

**Change for the cluster.** Release 2.0.2 of the AVM cluster module takes at most two network intents and no Solution Builder Extension, so it cannot deploy every design. The root now calls `modules/azure-local-cluster`, which is made from that release and sends what Microsoft's ARM template sends; [its README](modules/azure-local-cluster/README.md) lists the differences. The logical networks still use the AVM module. Return to the registry module when a release takes both.

| Option | What it is | Checked facts |
|---|---|---|
| A. Bicep owns them (document it) | Keep the cluster, logical networks and images in Bicep. Terraform stops at the Azure foundation. | No new code. Two tools stay for one estate: state the split in `docs/terraform.md`. |
| B. AVM modules | `Azure/avm-res-azurestackhci-cluster/azurerm` 2.0.2, `avm-res-azurestackhci-logicalnetwork` 2.0.0 and `avm-res-azurestackhci-virtualmachineinstance` 2.1.1, all Available. | Matches the AVM rule. There is no AVM Terraform module for marketplace gallery images, so images need option C. |
| C. `azurerm` resources for what has no module | `azurerm_stack_hci_marketplace_gallery_image` for images; the `azurerm_stack_hci_*` resources exist for cluster, logical network, storage path and virtual hard disk too. | The provider has them (checked against `azurerm` 4.81). Use them only where B has no module. |

Decision: B for the cluster and logical networks, C for images, in its own root `environments/azure-local-cluster` (see its README). The AVM virtual machine instance module is not used because `infrastructure.yml` has no key for Azure Local VM instances. A plan is reviewed by the owner before any `apply`. The two open points were settled like this:

- **Secrets.** The passwords are read from Key Vault with data sources in the root (never a variable file, never a literal). The AVM release requires `service_principal_id` and `service_principal_secret` as inputs; the module here does not have them, and no client secret exists anywhere. Microsoft Learn (deploy by ARM template) shows the ARB service principal and client secret step only for Azure Local 2411.3 and earlier.
- **`azuread` conflict.** The AVM cluster module requires `hashicorp/azuread ~> 2.50.0` (2.50.x only), while the rest of the repository pins `~> 3.0`. Terraform picks one version of a provider per configuration, so the cluster module lives in its own root with `azuread ~> 2.50.0` and the other roots keep 3.0. Recheck when a cluster module release allows 3.x. The pin of the foundation roots is not lowered.

## Moving an existing landing zone state

Before registry 5.0.62 (owner directive D121) the landing-zone module had one resource per role of the fixed hierarchy: `azurerm_management_group.root`, `platform`, `identity`, `connectivity`, `management`, `security` and `landing_zones`, and the subscription associations `connectivity[0]`, `identity[0]`, `management[0]`, `security[0]` and `azure_local[0]`. The module now builds the tree from `landing_zone.management_groups[]` (`name` and `parent`) and keys every group by its name, level by level (`level0["<name>"]` to `level5["<name>"]`), and every association by the subscription's name (`subscriptions["<name>"]`). On a state written by the old module, `terraform plan` would destroy every management group and create it again. Move the state first:

```powershell
# 1. List the moves for this environment (reads infrastructure.yml only; changes nothing). Keep the file out of the repository.
pwsh config/variables/scripts/New-TerraformStateMoveList.ps1 -InfrastructureFile ./infrastructure.yml -OutputPath D:\work\iac\state-moves.txt

# 2. In the root module, with the generated backend, check what the state holds.
cd src/terraform/environments/azure-local
terraform init -backend-config=D:\work\iac\terraform\azure-local\backend.hcl
terraform state list module.landing_zone

# 3. Back up the state, run each command of state-moves.txt, then plan.
terraform state pull > D:\work\iac\azure-local.tfstate.backup
terraform state mv 'module.landing_zone.azurerm_management_group.root' 'module.landing_zone.azurerm_management_group.level0["mg-iic"]'
# ... the other lines of state-moves.txt ...
terraform plan -var-file=D:\work\iac\terraform\azure-local\terraform.tfvars.json
```

What the list holds, per old address (the script computes the level of each group the way the module does):

| Old address (in `module.landing_zone`) | New address | Kind |
|---|---|---|
| `azurerm_management_group.<role>` | `azurerm_management_group.level<N>["<name of the group with that role>"]` | Move |
| `azurerm_management_group_subscription_association.<role>[0]` (connectivity, identity, management, security) | `...association.subscriptions["<name of the subscription with that role>"]` | Move, when that subscription has an `id` and a `management_group` |
| `azurerm_management_group_subscription_association.azure_local[0]` | `...association.subscriptions["<name of the subscription whose id is azure.subscription_id>"]` | Move, as above |
| an association the old module never made (its subscription had no id) | none | None: no command |
| an association the module no longer makes | none | Forget: `terraform state rm`, which keeps the association in Azure |
| a role no group of the file has | none | Check: no command; `terraform state list` says whether the old state has it |

Run the lines in bash, or in PowerShell 7.3 or later (it passes the double quotes inside the single-quoted address on to `terraform`). Skip a line whose old address `terraform state list` does not show. After the moves `terraform plan` must show no management group and no association to destroy; it may show an in-place change (a display name, or an association that now sits under the group `management_group` names). Restore the backup with `terraform state push` if it does not. The script ends with exit code 2 when two groups (or two subscriptions) share a role, or when a parent chain loops or is deeper than six levels.

## Remote state

The backend blocks are empty (`backend "azurerm" {}`). The settings come from `backend.hcl`, which the generator writes from `devops.state`. There is no key and no SAS token: sign-in is by Microsoft Entra ID.

## Format and validate

```powershell
terraform fmt -check -recursive src/terraform
cd src/terraform/environments/azure-local; terraform init -backend=false; terraform validate
# every module and root, offline:
Invoke-Pester tests/terraform
```
