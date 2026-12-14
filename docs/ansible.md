# Ansible in the toolkit

`src/ansible` holds the Ansible route for the on-premises tasks of the Implementation guide that can be done remotely. It is an alternative to the PowerShell scripts in `scripts/deploy`: use one route per step, never both. The guide page is [Ansible Playbooks](https://azurelocal.cloud/docs/automation/03-automation-guides/ansible) of the documentation site. Where Ansible is not the route, the PowerShell script is, and the table "Coverage by guide task" below says why.

## Layout

```text
src/ansible/
├── .ansible-lint            # profile moderate; run from this folder
├── .yamllint                # the yamllint settings of the whole tree
├── ansible.cfg              # no become method: the plays set become themselves
├── collections/requirements.yml   # every collection pinned to an exact version
├── inventory/               # hosts.yml.example and cicd-runners.yml.example; the real hosts.yml, group_vars/ and host_vars/ are generated and git-ignored
├── playbooks/               # 00-cicd-runner, 01-ad-preparation, 02-os-configuration, 03-arc-registration, 04-monitoring-setup, 05-management-vms, 06-bios-idrac-validation, site
├── roles/                   # one folder per role, each with a README
└── vars/                    # vars-file examples (os-configuration.yml.example, vault.yml.example)
```

The playbook numbers are the order the playbooks were written in, not the guide order; `site.yml` runs them in guide order (05, 01, 02, 03, 04). The numbers and the role folder names are kept because the documentation site and the variable registry (`tools.ansible.variables`, which names each role by the path of its `defaults/main.yml`) refer to them.

## Requirements

- Control node: Linux or macOS (or WSL), Ansible 2.15 or later with ansible-core, Python 3.10 or later, signed in to Azure where a role reads a Key Vault secret. PowerShell 7 for the two roles that start a script (`azurelocal_os_configuration`, `azurelocal_bios_idrac_validation`).
- Targets: WinRM with Kerberos on port 5986 (`cluster_nodes`, `domain_controllers`).
- Collections, pinned in `collections/requirements.yml` to the versions the playbooks were checked against:

```bash
ansible-galaxy collection install -r src/ansible/collections/requirements.yml
```

| Collection | Version |
| --- | --- |
| `azure.azcollection` | 4.3.0 |
| `microsoft.ad` | 1.12.1 |
| `ansible.windows` | 3.9.2 |
| `community.windows` | 3.3.0 |
| `community.general` | 14.1.0 |

## Official modules first

A task uses the official, validated module of a collection wherever one covers it; PowerShell (`win_powershell`) is kept only where no module does the work. The documentation page of each module is linked in the README of its role. The version in each row is the pinned version of its collection; the module code was read in that version.

| Task | Role | Module | Documentation |
| --- | --- | --- | --- |
| Conditional forwarders of the Azure Arc zones | `ad-preparation` | `ansible.windows.win_dns_zone` (`type: forwarder`) | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_dns_zone_module.html> |
| Firewall rules of the syslog and SNMP ports (Windows) | `syslog-receiver` | `ansible.windows.win_firewall_rule` | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_firewall_rule_module.html> |
| Git for Windows and PowerShell 7 on a Windows runner | `cicd_runner` | `ansible.windows.win_package` after `win_get_url` | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_package_module.html> |
| Az, powershell-yaml and Pester on a Windows runner | `cicd_runner` | `community.windows.win_psmodule` | <https://docs.ansible.com/projects/ansible/latest/collections/community/windows/win_psmodule_module.html> |
| Azure Monitor Agent extension (from the controller) | `monitoring-agents` | `azure.azcollection.azure_rm_arcmachineextensions` | <https://docs.ansible.com/projects/ansible/latest/collections/azure/azcollection/azure_rm_arcmachineextensions_module.html> |
| WAC readiness probe | `wac-server` | `ansible.windows.win_uri` | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_uri_module.html> |

Kept as PowerShell, because no official module does the work: `New-HciAdObjectsPreCreation`, DNS server forwarders (`Set-DnsServerForwarder`), the wait for AD DS after promotion, the Azure Local Arc registration (`Invoke-AzStackHciArcInitialization`; `azure.azcollection` has the generic Arc servers role `azure_arc`, not the Azure Local bootstrap), the runner registration commands, the data disk initialisation and the sleep settings of a ZTP runner, and Kerberos constrained delegation of the WAC gateway. The roles `azurelocal_os_configuration` and `azurelocal_bios_idrac_validation` start a toolkit script by design (see their READMEs). `azure_rm_monitordatacollectionrules` is not used because no role creates a data collection rule. Sign-in of every Azure module is the controller's federated or OIDC sign-in, never a client secret (the exception of `arc-registration` is described below).

## Variables and secrets

Every deployment value comes from `infrastructure.yml`: `config/variables/scripts/New-IacVariableFiles.ps1 -Target Ansible` writes `inventory/hosts.yml`, `inventory/group_vars/all.yml` and `inventory/host_vars/<host>.yml`, and every key is registered in `config/variables/schema/master-registry.yaml` (`tools.ansible.variables`). No secret is in a file. Pass the few that cannot be a Key Vault reference with Ansible Vault at run time (`-e @vault.yml`, created with `ansible-vault create vault.yml`): `domain_admin_password`, `ansible_password` of a Windows runner, `cicd_runner_registration_token` (only with `cicd_runner_token_source: variable`). The LCM and DSRM passwords are read from the Key Vault secrets the file references; the BMC login of the BIOS check is read by the script from the reference in the file.

**Arc registration sign-in:** the role `arc-registration` uses no client secret. The Ansible controller signs in first with a federated credential (OIDC; in a pipeline `azure/login` or the service connection, standalone `az login --service-principal --federated-token`, a certificate or a user), and the role takes a short-lived ARM access token from that sign-in for each node and passes it to `Invoke-AzStackHciArcInitialization -ArmAccessToken` in a task with `no_log`. It stops with a message when there is no sign-in. See `src/ansible/roles/arc-registration/README.md`.

## How to run

Run from `src/ansible`. Always run `--check --diff` first and read the output; a play marked "read only" changes nothing. These commands are documentation: running them changes the targets.

| Playbook | Guide task | Hosts | First (nothing changes) | Then |
| --- | --- | --- | --- | --- |
| `05-management-vms.yml` | Part 2, Phase 4, VM configuration (domain controllers) | `domain_controllers` | `ansible-playbook -i inventory/hosts.yml playbooks/05-management-vms.yml -e @vault.yml --check --diff` | the same without `--check --diff` |
| `01-ad-preparation.yml` | Part 3, Phase 1, tasks 01, 02, 05 | first of `domain_controllers` | `... playbooks/01-ad-preparation.yml -e @vault.yml --check --diff` | without `--check --diff` |
| `06-bios-idrac-validation.yml` | Part 4, Phase 1, task 04 | `localhost` | `ansible-playbook playbooks/06-bios-idrac-validation.yml -e azurelocal_bios_idrac_validation_infrastructure_file=/srv/azurelocal/infrastructure.yml --check --diff` (read only: the same without `--check`) | fix drift with task 05 in PowerShell, run it again |
| `02-os-configuration.yml` | Part 4, Phase 3 (all steps; task 15 is the combined script) | `localhost` | `ansible-playbook playbooks/02-os-configuration.yml -e @/srv/azurelocal/os-configuration.yml --check` (Plan only) | without `--check`: Plan, pause for approval, Apply |
| `03-arc-registration.yml` | Part 4, Phase 4, tasks 01, 02, 04 | `cluster_nodes` | `... playbooks/03-arc-registration.yml --check --diff` (the controller is signed in with `az login` first, federated credential) | without `--check --diff` |
| `04-monitoring-setup.yml` | Part 5, Phase 2 | `cluster_nodes` | `... playbooks/04-monitoring-setup.yml --check --diff` | without `--check --diff` |
| `00-cicd-runner.yml` | Part 1, CI/CD infrastructure | generated runner groups | `ansible-playbook -i inventory/cicd-runners.yml playbooks/00-cicd-runner.yml --check --diff` | without `--check --diff` |
| `site.yml` | 05, 01, 02, 03, 04 in order | all | `... playbooks/site.yml -e @vault.yml -e azurelocal_os_configuration_infrastructure_file=./infrastructure.yml --check --diff` | without `--check --diff` |

`06-bios-idrac-validation.yml` is not in `site.yml`: it runs before the operating system is installed. Run a part of `site.yml` with `--tags` (`ad-preparation`, `os-configuration`, `arc-registration`, `monitoring`). In check mode, tasks that run a PowerShell script on a target report what they would run; the OS configuration role runs its Plan pass, which is read only.

## Roles and the guide task each covers

| Role | Guide task | Notes |
| --- | --- | --- |
| `domain-controller` | Part 2, Phase 4, VM configuration | AD DS promotion, DNS forwarders |
| `ad-preparation` | Part 3, Phase 1, tasks 01, 02, 05 | OU and LCM user (`New-HciAdObjectsPreCreation`), security groups and members, optional computer objects, conditional forwarders (`win_dns_zone`) |
| `azurelocal_bios_idrac_validation` | Part 4, Phase 1, task 04 | read only; starts `Test-BiosIdracSettings.ps1` |
| `azurelocal_os_configuration` | Part 4, Phase 3, tasks 01 to 16 | front end of `Invoke-AzureLocalOsConfiguration.ps1`; the engine stays PowerShell |
| `arc-registration` | Part 4, Phase 4, tasks 01, 02, 04 | endpoint check, `Invoke-AzStackHciArcInitialization`, `azcmagent show`; client secret exception |
| `monitoring-agents` | Part 5, Phase 2 | Azure Monitor Agent extension, created from the controller with `azure_rm_arcmachineextensions` |
| `cicd_runner` | Part 1, CI/CD infrastructure | self-hosted runner on an existing host |
| `wac-server`, `syslog-receiver` | none | out of scope, run by no playbook |

## Coverage by guide task

Parts 3 and 4, Phases 1 to 6. "PowerShell" means the script under `scripts/deploy` is the route and no Ansible role exists; the reason is given. The guide pages name Ansible only on the Arc registration page and in the Automation guide, so for every other task the PowerShell script is the documented route.

| Guide task | Route | Why, when PowerShell |
| --- | --- | --- |
| P3 Ph1 t01 OU and pre-creation artifacts | Ansible `ad-preparation` | |
| P3 Ph1 t02 security groups | Ansible `ad-preparation` | |
| P3 Ph1 t03 DNS node A records | PowerShell `New-DnsNodeRecords.ps1` | Gap: no role yet (see Gaps) |
| P3 Ph1 t04 service and admin accounts | PowerShell `New-ADAccounts.ps1`, `New-BreakGlassSecret.ps1` | Creates accounts and a generated secret; the toolkit rule is that no role generates or stores a password |
| P3 Ph1 t05 group assignments | Ansible `ad-preparation` (members of the groups) | |
| P3 Ph2 t01 to t05 (hardware inspection, network service and Opengear verification, sign-off, environment checker) | PowerShell | They probe devices and services from the management host and write a sign-off report; the devices (console server, switches, BMCs) are not Ansible hosts and the generated inventory has no entry for them |
| P3 Ph3 t01 to t04 (Opengear, Dell switch configuration, firewall endpoints, network validation) | PowerShell | Network devices and the firewall are configured through their own APIs from templates; no Ansible collection for them is pinned and the generated inventory has no entry for them |
| P4 Ph1 t01, t03 DHCP reservations | PowerShell | The DHCP server is the network team's system; not an inventory host |
| P4 Ph1 t02 hardware discovery (Redfish) | PowerShell `Get-HardwareInventory.ps1`, `Invoke-HardwareDiscovery.ps1` | It writes back to `infrastructure.yml`, which Ansible does not do; the generated inventory has no BMC addresses |
| P4 Ph1 t04 BIOS and iDRAC validation | Ansible `azurelocal_bios_idrac_validation` | Read only wrapper of the script |
| P4 Ph1 t05 BIOS and iDRAC remediation | PowerShell `Set-BiosIdracSettings.ps1` | Changes firmware settings and can reset the machine; an operator decision after the report |
| P4 Ph2 OS installation (manual and Simplified provisioning) | PowerShell, Sonar, ZTP | Virtual media, USB media and Azure-side provisioning, not a remote configuration of a running host |
| P4 Ph3 t01 to t16 OS configuration | Ansible `azurelocal_os_configuration` | Tasks 11 to 14 are conditional steps of the same wrapper |
| P4 Ph4 t01 pre-registration validation | Ansible `arc-registration` (endpoint check only) | The Azure CLI checks of the PowerShell route are not reproduced |
| P4 Ph4 t02 register nodes | Ansible `arc-registration` | Client secret exception; the PowerShell route is secret free |
| P4 Ph4 t03 monitor bootstrap | PowerShell | Watches the Arc agent and Azure-side status; not a configuration task |
| P4 Ph4 t04 verify registration | Ansible `arc-registration` (`azcmagent show`) | |
| P4 Ph5 cluster deployment (portal, ARM, validate) | PowerShell and ARM | An Azure Resource Manager deployment, not a remote configuration of the nodes |
| P4 Ph6 post-deployment (t01 to t11) | PowerShell `Invoke-AzureLocalPostDeployment.ps1` | One orchestrated script with its own step file (`PostDeploymentSteps.psd1`) that works through the cluster and Azure; no role yet |

The identity and storage models control which tasks run: local identity skips the AD stages and domain join, while the storage model can remove the Mpio and SanVerify steps from an explicit OS configuration step list. Ansible does not deploy the cluster; `site.yml` runs only the stages listed in the `src/ansible` README. That README also lists the management VM prerequisites.

## Gaps

- No role for P3 Ph1 t03 (DNS node A records), P3 Ph1 t04 and P4 Ph6. They stay PowerShell.
- `azurelocal_bios_idrac_validation` has a `defaults/main.yml` with its four variables, each registered under `tools.ansible.variables` (`azurelocal_bios_idrac_validation_infrastructure_file` at run time, with no default; `..._toolkit_root`, `..._pwsh` and `..._report_root` settings of the code, class c). The generator writes nothing for them: they are role settings, not keys of `infrastructure.yml`.
- The role folders `ad-preparation`, `arc-registration`, `domain-controller`, `monitoring-agents`, `syslog-receiver` and `wac-server` contain a hyphen, which ansible-lint's `role-name` rule rejects. The rule is skipped in `.ansible-lint` because the registry names the roles by folder path; renaming needs the registry change first.
- `arc-registration` needs a client secret (see above).

## Checks

```bash
cd src/ansible
ansible-lint playbooks/ roles/
yamllint .
ansible-playbook -i inventory/hosts.yml playbooks/<name>.yml --syntax-check    # inventory/hosts.yml is a copy of hosts.yml.example
```

```powershell
Invoke-Pester ./tests/ansible        # syntax-check of every playbook (skipped when Ansible is not installed), layout, pins, docs, registry keys
Invoke-Pester ./tests/variables/AnsibleValues.Tests.ps1, ./tests/variables/IacVariables.Tests.ps1
```
