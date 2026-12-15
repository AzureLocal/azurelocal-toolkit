# Management VM

## Purpose

This folder documents setup and verification for a Windows Server management VM that runs the automation routes: PowerShell, Terraform, Ansible through WSL, and Bicep. See [Microsoft Learn: Windows virtual machines](https://learn.microsoft.com/azure/virtual-machines/windows/overview).

The VM is deployed by `src/bicep/main.management-vm.bicep`, through `src/bicep/modules/management-vm.bicep`. The module uses the Azure Verified Module `compute/virtual-machine` and a system-assigned managed identity. The VM has no public IP; connect through Azure Bastion.

The example parameter file is `src/bicep/parameters/management-vm.example.bicepparam`. When the parameter file compiles, the admin password is read from the `AZL_MANAGEMENT_VM_ADMIN_PASSWORD` environment variable. Never put a password literal in a file.

**Rules:** No client secret anywhere. Use PowerShell 7 only. Do not put lab facts in this folder; examples use placeholders only.

## What is in this folder

| File | Purpose |
|---|---|
| `Install-ManagementVmTools.ps1` | Installs the management tools and clones the toolkit on the VM. |
| `Test-ManagementVmTools.ps1` | Read-only verifier for the tools and optional toolkit clone. |

## Order of use

1. Deploy the VM with the Bicep template using `az deployment group create` and the parameter file; see the Bicep README.
2. Connect to the VM through Azure Bastion.
3. In an elevated PowerShell 7 session on the VM, run `Install-ManagementVmTools.ps1` with `-ToolkitRepository` and `-ToolkitPath`.
4. Run `Test-ManagementVmTools.ps1 -ToolkitPath <path>`.
5. Sign in with `az login` or the federated credential. See the deployment identity model in the Implementation guide. Never use a client secret.

## Parameters

### `Install-ManagementVmTools.ps1`

Run this script **on the VM** in an elevated PowerShell 7 session. It supports `-WhatIf` and signs in to nothing.

| Parameter | Requirement | Description |
|---|---|---|
| `ToolkitRepository` | Mandatory | Toolkit repository to clone. |
| `ToolkitPath` | Mandatory | Absolute path for the toolkit clone. |
| `WslDistribution` | Optional; defaults to `Ubuntu` | WSL distribution to install and use. |

The script installs PowerShell modules (`Az.Accounts`, `Az.Resources`, `Az.KeyVault`, `powershell-yaml`, and Pester 5.9.1), Git, Azure CLI, the Bicep CLI through Azure CLI, and Terraform 1.9.0 or later through winget. It installs the RSAT features `RSAT-Clustering-PowerShell`, `RSAT-AD-PowerShell`, and `RSAT-Hyper-V-Tools` on this management host, not on a cluster node. It also installs the WSL distribution and an Ansible control node in WSL: `ansible-core` 2.21.5 in `~/.venv-ansible`, with `azure.azcollection` 4.3.0, `microsoft.ad` 1.12.1, and `ansible.windows` 3.9.2.

### `Test-ManagementVmTools.ps1`

| Parameter | Requirement | Description |
|---|---|---|
| `ToolkitPath` | Optional | Path to the toolkit clone to check. |

The verifier is read-only. It prints a results table and exits with code `0` when every check passes, or `1` otherwise.

### Infrastructure keys

In `config/variables`, under the `management_vm` section:

| Key | Value |
|---|---|
| `name` | VM name |
| `resource_group` | Resource group |
| `size` | VM size |
| `image_sku` | Image SKU |
| `os_disk_type` | OS disk type |
| `admin_username` | Administrator username |
| `admin_password` | Secret reference |
| `subnet_id` | Subnet ID |
| `toolkit_repository` | Toolkit repository |
| `toolkit_path` | Toolkit path |
| `wsl_distribution` | WSL distribution |

## What the verifier checks

| Area | Checks |
|---|---|
| Tools | PowerShell 7, Azure CLI 2.60.0 or later, Bicep CLI, Terraform 1.9.0 or later, and Git |
| PowerShell modules | `Az.Accounts`, `Az.Resources`, `Az.KeyVault`, `powershell-yaml`, and Pester 5.9.1 |
| WSL and Ansible | WSL distribution; `ansible-core` 2.21.5 in WSL; `azure.azcollection` 4.3.0, `microsoft.ad` 1.12.1, and `ansible.windows` 3.9.2 |
| RSAT | `RSAT-Clustering-PowerShell`, `RSAT-AD-PowerShell`, and `RSAT-Hyper-V-Tools` |
| Toolkit | Toolkit clone at `-ToolkitPath`, when supplied |

## Tests

`tests/management-vm/ManagementVm.Tests.ps1` uses Pester 5.9.1, mocks only, and runs offline:

1. `Import-Module Pester -RequiredVersion 5.9.1`
2. `Invoke-Pester ./tests/management-vm`

## Limits

These scripts do not sign in to Azure, deploy resources, create role assignments, or install Windows roles on cluster nodes. The scripts were tested with mocks only, not on a VM. The Bicep template was compiled, not deployed.
