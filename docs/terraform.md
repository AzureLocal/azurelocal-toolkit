# Terraform

Terraform for the Azure side of the Implementation guide. It is an alternative route to the PowerShell scripts in `scripts/deploy`: do not run both routes for the same resource. Guest configuration and the on-premises work stay with PowerShell and Ansible. See also the guide page [Terraform modules](https://azurelocal.cloud/docs/automation/automation-guides/terraform) and the module-level READMEs under `src/terraform/modules/<name>/README.md`.

Every value comes from `infrastructure.yml` through the generated `terraform.tfvars.json` (`config/variables/scripts/New-IacVariableFiles.ps1`; the mapping is in `config/variables/schema/master-registry.yaml`, `tools.terraform.variables`). The Terraform code has no value of its own for the facts of an environment. A secret is never in a file: the generator writes `not-written.txt` and names the `TF_VAR_*` variable that supplies each one.

## Layout

```
src/terraform/
├── backend/                    bootstrap of the remote state (run once, local state)
├── modules/
│   ├── landing-zone/           management groups, subscription placement, resource groups
│   ├── resource-providers/     resource provider registration
│   ├── cost-budgets/           Cost Management budgets
│   ├── entra-identity/         deployment service principal (federated credential), Entra security groups
│   ├── networking/             VNet, subnets, NSGs, NAT gateway, VPN gateway, Bastion
│   ├── arc-gateway/            Azure Arc gateway (azapi)
│   ├── identity/               Key Vaults, role assignments, managed identities
│   ├── monitoring/             Log Analytics workspace, action group
│   ├── security/               Defender for Cloud security contact, Azure Policy
│   ├── compute/                management VMs
│   └── cicd-runner/            self-hosted CI/CD runners
└── environments/
    ├── azure-local/            root: the Azure foundation
    └── cicd-infra/             root: CI/CD runners (01-cicd-infra)
```

## Sign-in and state (no client secret)

The toolkit forbids a client secret, so no Terraform file sets one and the tests fail if one appears.

- Every `azurerm` and `azuread` provider block sets `use_oidc = true`. In a pipeline, workload identity federation supplies the token (`ARM_CLIENT_ID`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID` and the OIDC request variables the pipeline provides; GitHub Actions and Azure DevOps service connections with workload identity federation do this). On a workstation the provider uses the Azure CLI session (`az login`). On a runner VM, `ARM_USE_MSI=true` with `ARM_CLIENT_ID` uses its managed identity.
- The state is an Azure Blob container created by `backend/` from `devops.state`. Every `backend "azurerm"` block sets `use_azuread_auth = true` and `use_oidc = true`: access is by Microsoft Entra ID and the role Storage Blob Data Contributor, with no account key and no SAS token. The state holds generated values, so keep the container private.
- The backend settings are not in the code. The generator writes `backend.hcl` from `devops.state` (`resource_group`, `storage_account`, `container`, and the state key of each environment) and you pass it at init.
- The deployment service principal that `entra-identity` creates has one federated credential and no secret.

## How to run it (document only)

These commands change Azure. Read each plan before you apply it, and run them yourself.

```powershell
# 1. Write the variable files from infrastructure.yml. Keep the output folder out of the repository.
pwsh config/variables/scripts/New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory D:\work\iac

# 2. Bootstrap the remote state (once).
cd src/terraform/backend
terraform init
terraform plan  -var-file=D:\work\iac\terraform\backend\terraform.tfvars.json -out=tfplan
terraform apply tfplan

# 3. The Azure foundation.
cd ../environments/azure-local
terraform init -backend-config=D:\work\iac\terraform\azure-local\backend.hcl
terraform plan  -var-file=D:\work\iac\terraform\azure-local\terraform.tfvars.json -out=tfplan
terraform apply tfplan
```

The same steps with `environments/cicd-infra` deploy the runners. Secrets come from the environment: `$env:TF_VAR_vm_admin_password`, `$env:TF_VAR_vpn_shared_key`.

## Check it offline

The checks need no sign-in and change nothing in Azure (`init` downloads the providers from the public registry):

```powershell
terraform fmt -check -recursive src/terraform
Invoke-Pester tests/terraform
```

`tests/terraform/Terraform.Validate.Tests.ps1` runs `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` on every module and root (in a temporary copy, so no `.terraform` folder lands in the repository), and checks the sign-in rules and that every module has a README. It is skipped, with a message, when `terraform` is not on the PATH. A module that declares provider aliases (`cicd-runner`) cannot be validated alone; the test checks that a root calls it, and the root validation covers it. `tests/variables/TerraformValues.Tests.ps1` checks that every variable is registered and no file holds a value an environment chooses.

## Modules and the guide task each covers

| Module | Guide task (Implementation, 02-azure-foundation unless stated) | PowerShell equivalent | In a root |
|---|---|---|---|
| `landing-zone` | Phase 01 task 01 management groups, task 03 resource groups, placement of task 02 subscriptions | `phase-01-landing-zones` | azure-local |
| `resource-providers` | Phase 02 task 01 register, task 02 verify | `phase-02-resource-providers` | not yet |
| `cost-budgets` | Phase 01 task 04 cost budgets | `Deploy-CostBudgets.ps1` | not yet |
| `entra-identity` | Phase 03 task 01 deployment service principal, task 02 Entra security groups | `phase-03-rbac-permissions` | not yet |
| `identity` | Phase 03 task 02 role assignments, phase 04 task 10 Key Vault | `phase-03-rbac-permissions`, `task-10-key-vault` | azure-local |
| `networking` | Phase 04 tasks 01 VNet, 02 VPN gateway, 03 site-to-site, 05 Bastion, 06 NSGs, 07 NAT gateway | `02-manual-deployment` | azure-local |
| `arc-gateway` | Phase 04 task 08 Arc gateway | `task-08-arc-gateway` | not yet |
| `monitoring` | Phase 04 task 09 Log Analytics (and the action group) | `05-operational-foundations/phase-02-monitoring-observability` | azure-local |
| `security` | Azure Policy and Defender for Cloud contact | `05-operational-foundations/phase-04-security-governance` | azure-local |
| `compute` | Phase 04 task 11 management VMs | `task-11-deploy-management-vms` | azure-local |
| `cicd-runner` | 01-cicd-infra (Implementation) and automation `01-cicd-infra` task 06 deploy runners | `scripts/deploy/01-cicd-infra` | cicd-infra |
| `backend` (not a module) | Remote state for every root | `phase-01-cicd-setup` | run on its own |

"Not yet" means the module validates and has a README, but no root passes it values: each needs its variables registered in the master registry (see the gaps below), and the generator then writes them. Until then use the module from a root of your own, or use the PowerShell script.

## Not covered by Terraform, and why

| Guide task | Why |
|---|---|
| Phase 01 task 02 create subscriptions | Subscription creation needs a billing scope (an enrollment, MCA or MPA account) that the toolkit does not hold in `infrastructure.yml`, and Azure creates it only for a billing role. Placement is covered by `landing-zone`. |
| Phase 04 task 04 point-to-site VPN | The point-to-site settings are part of the `azurerm_virtual_network_gateway` resource (`vpn_client_configuration`), so they belong in the `networking` module, which needs new registered variables. The PowerShell script remains the route. |
| Phase 05 task 01 PIM and Conditional Access | Deferred in the toolkit (`scripts/deferred/pim-conditional-access`); tenant policy that needs Entra ID P2 and its own review. |
| Data collection endpoint, Azure Monitor Agent, Azure Local Insights association | The agent and the Insights association act on a cluster that exists only after deployment; the monitoring module stops at the workspace and the action group. |
| Windows Server subscription, Azure Hybrid Benefit | Settings on Arc machines and clusters that exist only after registration. |

## Registry keys the new modules need

The master registry and the generator are not changed by this work. To wire `resource-providers`, `cost-budgets`, `arc-gateway` and `entra-identity` into a root, register their variables in `tools.terraform.variables` with these sources:

| Module variable | Source key in `infrastructure.yml` |
|---|---|
| `resource_providers`, `provider_features` | computed: `Get-AzlArmMandatoryProvider` (and the simplified provisioning lists when `scenario.os_install` is `simplified`); no key lists them |
| `budgets` | `landing_zone.budgets[]` (name, scope, subscription, resource_group, amount, time_grain, start_date, end_date, thresholds, forecast_thresholds, contact_emails) |
| `name`, `resource_group_id`, `location` of `arc-gateway` | `networking.outbound.arc_gateway.name`, `.resource_group` with `azure.subscription_id`, `azure.location` |
| `allowed_features` of `arc-gateway` | a setting of the code (class c) |
| `deployment_identity` | `azure.automation_identity.name` and `.federated_credential.{name,issuer,subject,audience}` |
| `security_groups` | `identity.entra.groups[].name`, `.purpose` (no member key exists) |

`tests/variables/TerraformValues.Tests.ps1` fails on a variable with no registry entry, so it reports these four modules until the entries exist.

## Moving an existing landing zone state

See the state move section of [`src/terraform/README.md`](../src/terraform/README.md) (`config/variables/scripts/New-TerraformStateMoveList.ps1`).
