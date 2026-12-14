# Ansible for Azure Local

Ansible roles and playbooks for the on-premises steps of an Azure Local deployment: the domain controllers, Active Directory preparation, node OS configuration, Azure Arc registration and the monitoring agent, and the self-hosted CI/CD runners. They are an alternative route to the PowerShell scripts in `scripts/deploy` for the same tasks. Do not run both routes for the same step.

The values come from `infrastructure.yml` (owner directive D121). The roles have no values of their own for the facts of an environment (names, addresses, domain, cloud, versions): `config/variables/scripts/New-IacVariableFiles.ps1` writes the inventories and the variable files from the file, and the registry says, for every variable, which key it comes from. `tests/variables/AnsibleValues.Tests.ps1` fails when a deployment value is written into the code.

## Quick start

```powershell
# 1. Write the inventories and the variable files from infrastructure.yml, into the inventory folder (git ignores them there).
pwsh config/variables/scripts/New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory D:\work\iac -Target Ansible
```

```bash
# 2. Install the collections.
ansible-galaxy collection install -r src/ansible/collections/requirements.yml

# 3. Put the generated files in the inventory folder: hosts.yml, cicd-runners.yml, group_vars/ and host_vars/.
cp -r D:/work/iac/ansible/inventory/* src/ansible/inventory/

# 4. Pass the secrets at run time, then run all playbooks in order. Phase 3 needs the infrastructure file itself.
ansible-playbook -i src/ansible/inventory/hosts.yml src/ansible/playbooks/site.yml -e @vault.yml \
  -e azurelocal_os_configuration_infrastructure_file=./infrastructure.yml
```

`inventory/hosts.yml.example` and `inventory/cicd-runners.yml.example` are the generator's output for `config/variables/examples/infrastructure.example.yml`, and `tests/variables/fixtures/ansible/inventory/` holds its `group_vars` and `host_vars`; a test keeps them current. `inventory/hosts.yml`, `inventory/cicd-runners.yml`, `inventory/group_vars/` and `inventory/host_vars/` are git-ignored.

## Secrets

No secret is in a variable file, and no role generates a password. The Arc registration takes no secret at all: it uses the Azure sign-in of the controller (federated credential). The LCM user password and the DSRM password are read on the controller from the Key Vault secrets that `identity.active_directory.lcm_user.password` and `landing_zone.virtual_machines[].dsrm_password` reference (the same secrets the deployment reads). The variables below are never written. Pass them with Ansible Vault (`-e @vault.yml`) or the environment at run time:

| Variable | The file holds the reference at |
| --- | --- |
| `domain_admin_password` | `identity.active_directory.domain_join_account.password`, or `identity.active_directory.lcm_user.password` |
| `lcm_password`, `dc_dsrm_password` | only when the reference is not `keyvault://` |
| `ansible_password` (Windows runners), `ansible_ssh_private_key_file` (Linux runners, `--private-key`) | |
| `cicd_runner_registration_token` | (only with `cicd_runner_token_source: variable`) |

```bash
ansible-vault create vault.yml     # domain_admin_password
```

## Where each variable comes from

Every variable of the inventories, `group_vars/all.yml`, `host_vars`, and the role `defaults` and `vars` is registered in `config/variables/schema/master-registry.yaml` (`tools.ansible.variables`) with its class, source, `infrastructure_key` and `target`. See [Terraform and Ansible variable files](../../config/variables/docs/infrastructure-file.md#terraform-and-ansible-variable-files-schema-5617). A test fails when a variable is declared and not registered, registered and not declared, or when the registry default differs from the role default.

## Structure

```
src/ansible/
├── ansible.cfg                  # no become method: the plays set become themselves
├── collections/requirements.yml
├── inventory/
│   ├── hosts.yml.example        # generated: nodes[] and landing_zone.virtual_machines[] (also grouped by role)
│   └── cicd-runners.yml.example # generated: devops.runners[]
├── roles/
│   ├── azurelocal_bios_idrac_validation/ # read-only BIOS and BMC settings check (starts Test-BiosIdracSettings.ps1)
│   ├── ad-preparation/          # the OU and the LCM user (New-HciAdObjectsPreCreation), security groups, computer objects
│   ├── arc-registration/        # Azure Arc registration of the nodes
│   ├── monitoring-agents/       # Azure Monitor Agent extension, Azure Local Insights step
│   ├── domain-controller/       # AD DS promotion of management VMs, DNS forwarders
│   ├── wac-server/              # Windows Admin Center: deferred, no playbook runs it
│   ├── syslog-receiver/         # syslog forwarding: parked, no playbook runs it
│   └── cicd_runner/             # self-hosted CI/CD runner on an existing host
└── playbooks/                   # 00-cicd-runner, 01-ad-preparation, 02-os-configuration, 03-arc-registration, 04-monitoring-setup, 05-management-vms, 06-bios-idrac-validation, site
```

## Roles

- **domain-controller** (playbook 05): installs AD DS and promotes the VM as a new forest or a replica (`landing_zone.virtual_machines[].dc_promotion`), with the functional levels of `identity.active_directory` and the DSRM password from Key Vault. DNS forwarders: `identity.active_directory.dns_forwarders`; when empty, Azure DNS for a VM in Azure only.
- **ad-preparation** (playbook 01): runs Microsoft's `New-HciAdObjectsPreCreation` for the one dedicated OU (`identity.active_directory.ou_path`) and the LCM user, creates the security groups of `identity.active_directory.security_groups` in that OU with their members, the computer objects when `precreate_computer_objects` is true, and the conditional forwarders of the Azure Arc zones on a domain controller in Azure.
- **OS configuration** (playbook 02): runs the role `azurelocal_os_configuration` (its [README](roles/azurelocal_os_configuration/README.md): the variables, the credential, AWX), the front end of `Invoke-AzureLocalOsConfiguration.ps1`, on the controller. The wrapper reads `infrastructure.yml` itself. There is no second implementation in `src/ansible`.
- **azurelocal_bios_idrac_validation** (playbook 06): the read-only check of the BIOS and BMC settings of the nodes (Part 4, Phase 1, task 04). It starts `Test-BiosIdracSettings.ps1` on the controller; remediation stays PowerShell. See its [README](roles/azurelocal_bios_idrac_validation/README.md).
- **arc-registration**: checks the endpoints of the cloud (`scenario.cloud`) and runs `Invoke-AzStackHciArcInitialization` on each node.
- **monitoring-agents**: installs the Azure Monitor Agent extension on each node and notes the Azure Local Insights step. It creates no data collection rule: the rule Insights uses is the one the portal creates (`operations.monitoring.data_collection_rule`).
- **wac-server**, **syslog-receiver**: out of scope (class d); kept, not run.
- **cicd_runner**: configures an existing Linux or Windows host as a runner. See `playbooks/00-cicd-runner.yml` and the generated `inventory/cicd-runners.yml`.

For the guide task each role covers, the coverage by task, how to run each playbook and the known gaps, see [docs/ansible.md](../../docs/ansible.md).

## Collections

| Collection | Version (pinned) | Purpose |
| --- | --- | --- |
| `azure.azcollection` | 4.3.0 | Azure resource management, Key Vault secrets |
| `microsoft.ad` | 1.12.1 | Active Directory (groups, computers, domain controllers) |
| `ansible.windows` | 3.9.2 | Core Windows modules |
| `community.windows` | 3.3.0 | Extended Windows modules |
| `community.general` | 14.1.0 | General utilities |

## Identity and storage models, and the stage chain

The identity model is set by `scenario.identity` in `infrastructure.yml` and written to group variables as `azurelocal_identity_provider`. The configuration script is `config/variables/scripts/New-IacVariableFiles.ps1`, registered in `master-registry.yaml`. A missing or invalid value stops the run and instructs you to regenerate `group_vars`.

With `active_directory`, the AD stages run. With `local_identity`, playbooks 05 and 01 print that they are skipped; their tasks and roles run only with `active_directory`. The OS configuration wrapper removes `DomainJoin` from an explicit step list and reports that domain join is not applicable. See [Microsoft Learn](https://learn.microsoft.com/azure/azure-local/deploy/deployment-local-identity-with-key-vault).

| `site.yml` order | Playbook | What it runs |
| --- | --- | --- |
| 1 | 05 - Domain controllers | Active Directory only |
| 2 | 01 - AD preparation | Active Directory only |
| 3 | 02 - OS configuration | Starts `Invoke-AzureLocalOsConfiguration.ps1` on the controller; Ansible does not connect to the nodes |
| 4 | 03 - Arc registration | Arc registration |
| 5 | 04 - Monitoring | Monitoring |

`site.yml` starts with a Deployment model play that validates the identity model. It ends with a Stages Ansible does not run play, tagged `deployment-chain`, which prints the stages below. Ansible does not deploy the cluster.

- Azure foundation: Terraform and Bicep.
- OS provisioning: `azurelocal-ztp`, using PowerShell.
- Pre-cluster verification: PowerShell.
- Cluster deployment: PowerShell script `Invoke-AzureLocalArmDeployment.ps1` with an ARM template.
- Storage, logical networks, VM images, and SDN: PowerShell post-deployment scripts.
- Validation and day 2: PowerShell.

Playbook 06 (BIOS and iDRAC validation) and playbook 00 (CI/CD runners) are not in `site.yml`.

The storage model is set by `scenario.storage_architecture` (`s2d`, `san`, or `hybrid`) and written to group variables as `azurelocal_os_configuration_storage_architecture`. The role default is `s2d`. For an explicit step list, `azurelocal_os_configuration` removes the Mpio and SanVerify steps unless the model is `san` or `hybrid`, and prints which steps it removed. These steps cover MPIO and LUN checks. If the step list is empty, the PowerShell wrapper decides what to run: it applies Mpio only when the file declares a SAN. Its read-only SanVerify can also report visible LUNs when no SAN is declared. Nothing in this repository installs a Windows role or feature on a cluster node; Microsoft cluster deployment installs what it needs. See [Microsoft Learn](https://learn.microsoft.com/azure/azure-local/deploy/enable-external-storage).

## Management VM

Ansible runs on Linux, macOS, or WSL, not natively on Windows. ZTP and validation and day 2 need a Windows host; validation and day 2 need the Failover Clustering PowerShell module. Use a Windows host with WSL for Ansible, or a Windows host plus a Linux host.

| Tool | Needed for | Install page |
| --- | --- | --- |
| PowerShell 7 | PowerShell automation | [Install PowerShell](https://learn.microsoft.com/powershell/scripting/install/installing-powershell) |
| Az PowerShell module | Azure PowerShell; OS configuration also needs `powershell-yaml`, `Az.Accounts`, and `Az.KeyVault` | [Install Azure PowerShell](https://learn.microsoft.com/powershell/azure/install-azure-powershell) |
| Azure CLI | Azure CLI tooling | [Install the Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) |
| WSL | Running Ansible on a Windows host | [Install WSL](https://learn.microsoft.com/windows/wsl/install) |
| `ansible-core` and collections | Ansible automation; required collections are `azure.azcollection`, `microsoft.ad`, `ansible.windows`, `community.windows`, and `community.general` | [Install Ansible](https://docs.ansible.com/projects/ansible/latest/installation_guide/intro_installation.html) and [install collections](https://docs.ansible.com/projects/ansible/latest/collections_guide/collections_installing.html) |
| Terraform | Azure foundation | [Install Terraform](https://developer.hashicorp.com/terraform/install) |
| Bicep | Azure foundation | [Install Bicep](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install) |

Install the collections with `ansible-galaxy collection install -r src/ansible/collections/requirements.yml`. Collection versions are pinned in that file, which also states the `ansible-core` version the playbooks were checked against. Pipeline tool versions are in `devops.pipelines.tool_versions` in `infrastructure.yml`.

Sign in to Azure on the controller. Key Vault secrets are read there; no client secret is used. Network access is needed for WinRM with Kerberos to Windows targets on port 5986, and for Arc Run Command or WinRM on port 5985 to ISO-installed nodes during OS configuration.

A scripted bootstrap exists only for CI/CD runners, through the Terraform `cicd-runner` module and the `cicd_runner` role. There is no scripted bootstrap for an interactive management VM.

## Prerequisites

- Control node: Linux or macOS with Ansible 2.15 or later and Python 3.10 or later, signed in to Azure (the Key Vault secrets are read there). PowerShell 7 for playbook 02.
- Targets: WinRM with Kerberos, reachable on port 5986.
- Credentials: a domain account and the Azure service principal, passed at run time.
