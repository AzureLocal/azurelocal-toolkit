# Pipeline runner

## Purpose

Deploy one private Linux GitHub Actions runner for the Azure Local deployment pipelines in an Azure DevOps landing zone. The runner signs in with its user-assigned managed identity (UAMI) and GitHub Actions uses OpenID Connect (OIDC) federation. This root creates no client secret, and the runner registration credential is read from Key Vault at boot.

Modules: Azure Verified Modules (AVM) only. The AVM pins are in `main.tf`:
resource group 0.2.1, user-assigned identity 0.6.0, network security group 0.7.0, virtual network 0.23.0, role assignment 0.3.2, virtual machine 0.22.1.

## What it creates

| Component | Details |
| --- | --- |
| Resource group | Optional (`create_resource_group`); otherwise an existing group is referenced. |
| User-assigned managed identity | Attached to the VM. The system-assigned identity is disabled. |
| Federated credentials | One GitHub Actions OIDC subject per entry of `github_environments`, created by the identity module. |
| Network | Optional VNet and subnet with an NSG that has no inbound rule from the internet. An existing subnet can be used instead (`subnet_id`); attach an NSG to it yourself. |
| VM | One private Ubuntu 24.04 LTS runner with SSH public-key authentication only and a Premium_LRS OS disk. No public IP. |
| Role assignments | Key Vault Secrets User on the registration vault, plus only the entries of `role_assignments`. |

## Bootstrap on the VM

Cloud-init installs PowerShell 7 from the Microsoft package repository and runs `scripts/common/pipeline-runner/Install-PipelineRunner.ps1` with a base64 configuration. The script:

1. Installs Azure CLI, the pinned Az PowerShell module, powershell-yaml, Terraform (checksum from HashiCorp's SHA256SUMS) and Ansible tooling (ansible-core and azure.azcollection in a virtual environment).
2. Downloads the pinned GitHub Actions runner archive and checks it against `runner_sha256`.
3. If the runner is not yet configured, reads the registration credential from Key Vault with the UAMI (IMDS token, then the Key Vault REST API), exchanges it for a short-lived registration token, and configures the runner. The credential and the token are held as SecureString only and are never written to disk.
4. Installs and starts the runner service.

Rerunning the script on a configured host installs nothing new and does not register again.

## Least-privilege roles

The **deployment identity** that runs the Azure Local pipelines needs these roles, per Microsoft Learn ([Assign permissions for Azure Local deployment](https://learn.microsoft.com/azure/azure-local/deploy/deployment-arc-register-server-permissions)):

| Role | Scope | Why |
| --- | --- | --- |
| Azure Stack HCI Administrator | Azure Local resource group | Deploys the cluster. |
| Reader | Azure Local resource group | Reads the registered machines. |
| Key Vault Data Access Administrator | Deployment Key Vault only | Manages data-plane access to the deployment vault. |
| Key Vault Secrets Officer | Deployment Key Vault only | Reads and writes deployment secrets. |
| Key Vault Contributor | Deployment Key Vault only | Creates the vault (only when the deployment creates it). |
| Storage Account Contributor | Azure Local resource group | Creates the deployment storage account (only when the deployment creates it). |

ARM parameter retrieval from Key Vault needs the Azure RBAC action `Microsoft.KeyVault/vaults/deploy/action` on the vault. Create the custom role "Key Vault resource manager template deployment operator" and assign it at vault scope ([Use Azure Key Vault to pass secure parameter values during deployment](https://learn.microsoft.com/azure/azure-resource-manager/templates/key-vault-parameter)). Key Vault Secrets User alone does not grant this.

The **runner UAMI** receives Key Vault Secrets User on the registration vault, and nothing else by default. Add entries to `role_assignments` only for the scopes the runner deploys to. Do not grant Owner.

## Federated credential

For each `github_environments` entry the UAMI trusts this subject:

```text
repo:<owner>/<name>:environment:<environment>
```

`<owner>/<name>` comes from `github_repository`. The issuer is `https://token.actions.githubusercontent.com` and the audience is `api://AzureADTokenExchange`. Workflows must request `id-token: write`, run in a listed GitHub environment, and sign in with this UAMI's client ID. On the VM, Terraform and the Azure CLI use the managed identity (`ARM_USE_MSI=true`, `ARM_CLIENT_ID=<uami_client_id>`).

The registration credential is a GitHub PAT or GitHub App token stored in Key Vault. If a certificate is used instead of a PAT, store it in Key Vault as well. Neither is a client secret of the UAMI.

## Plan and apply

Copy `backend.hcl.example` and `terraform.tfvars.example` to local files, replace every example value, and set `runner_sha256` to the verified checksum of the chosen runner release. Do not commit local configuration or state files.

```sh
terraform init -backend-config=backend.hcl
terraform fmt -check -recursive
terraform validate
terraform test
terraform plan -var-file=terraform.tfvars -out=pipeline-runner.tfplan
terraform apply pipeline-runner.tfplan
```

`terraform test` uses mock providers and needs no Azure access.
