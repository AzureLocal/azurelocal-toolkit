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
