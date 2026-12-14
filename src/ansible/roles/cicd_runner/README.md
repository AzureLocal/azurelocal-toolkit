# Role: cicd_runner

Configures an existing Linux or Windows host as a self-hosted runner for GitHub Actions, GitLab CI/CD or Azure Pipelines (Part 1, CI/CD infrastructure, task 06), with the tools the pipelines need (Terraform, Bicep, PowerShell 7, Ansible with the collections of `collections/requirements.yml`). Run by `playbooks/00-cicd-runner.yml` with the generated `inventory/cicd-runners.yml` (from `devops.runners[]`). The same result as the Terraform module's first-boot script, for hosts that already exist.

## Variables

The settings of each runner (purpose, labels, pool, secret name, identity, admin user) are group variables of the generated `inventory/cicd-runners.yml`; `cicd_runner_platform` and `cicd_runner_scm_url` come from `group_vars/all.yml`. The tool versions and their checksums are settings of the code in `defaults/main.yml`; the argument specification is in `meta/argument_specs.yml`.

The registration credential is read from Key Vault by the host (its managed identity). Only with `cicd_runner_token_source: variable` is `cicd_runner_registration_token` passed, from Ansible Vault (`-e @vault.yml`), never in a file. `ansible_password` of a Windows runner and the SSH key of a Linux runner are passed at run time too.

## Example

```bash
ansible-playbook -i inventory/cicd-runners.yml playbooks/00-cicd-runner.yml --check --diff
ansible-playbook -i inventory/cicd-runners.yml playbooks/00-cicd-runner.yml --limit cicd_runners_windows -e @vault.yml
```

Tags: `cicd-runner` (set by the playbook).

## Official modules (Windows runner)

| Task | Module (collection, version) | Documentation |
| --- | --- | --- |
| Git for Windows, PowerShell 7 and Azure CLI installs | `ansible.windows.win_package` (ansible.windows 3.9.2), the first two after `ansible.windows.win_get_url` | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_package_module.html>, <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_get_url_module.html> |
| Az, powershell-yaml and Pester modules | `community.windows.win_psmodule` (community.windows 3.3.0) | <https://docs.ansible.com/projects/ansible/latest/collections/community/windows/win_psmodule_module.html> |
| Folders, PATH, environment variable, ZTP file server feature, downloads, unzip, Key Vault read over the metadata service | `win_file`, `win_path`, `win_environment`, `win_feature`, `win_get_url`, `win_unzip`, `win_uri` | the same collections |

Changes of behaviour, all visible in the role:

- `cicd_runner_git_windows_version` and `cicd_runner_powershell_windows_version` must name a release (the defaults do). An empty value no longer means "the current release": the installers come from the pinned release URL (`https://github.com/git-for-windows/git/releases/download/v<tag>/Git-<version>-64-bit.exe`, `https://github.com/PowerShell/PowerShell/releases/download/v<version>/PowerShell-<version>-win-x64.msi`), so no GitHub API call is made on the host.
- The PowerShell modules are installed by Windows PowerShell's `Install-Module` (scope AllUsers, into `C:\Program Files\WindowsPowerShell\Modules`, a folder PowerShell 7 searches as well) and no longer by `Install-PSResource` in PowerShell 7. An empty version still takes the current release. Pester 5 is installed next to the Pester 3 of Windows (`skip_publisher_check`); the earlier check skipped the install when any Pester was present.

Kept as PowerShell (`win_powershell`), with the reason:

- The data disk and the persistent ZTP folder (`cicd_runner_windows_init_data_disk`): the official modules (`win_initialize_disk`, `win_partition`, `win_format`, `win_acl`, `win_acl_inheritance`, `win_environment`) need the disk number and the drive letter from facts between the steps, and the step is opt-in and one time; it was not converted because it cannot be validated without a disk.
- Turning off sleep (`powercfg`): `community.windows.win_power_plan` selects a power plan, it does not set the standby and monitor timeouts.
- The runner registration (`config.cmd`, `gitlab-runner register`): no module exists.
