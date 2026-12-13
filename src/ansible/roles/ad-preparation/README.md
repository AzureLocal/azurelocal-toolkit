# Role: ad-preparation

Active Directory preparation for an Azure Local cluster (Part 3, Phase 1, tasks 01, 02 and 05 of the guide; the DNS node A records of task 03 and the service and administrator accounts of task 04 are PowerShell only): the dedicated OU and the LCM user with Microsoft's `New-HciAdObjectsPreCreation`, the security groups and their members, the computer objects of the nodes and the cluster (optional, an addition to the guide), and the conditional forwarders of the Azure Arc zones on a domain controller in Azure. Run by `playbooks/01-ad-preparation.yml` on the first host of `domain_controllers`. The PowerShell route is `scripts/deploy/03-onprem-readiness/phase-01-active-directory/`; use one route per step.

## Variables

| Variable | Source | Default |
| --- | --- | --- |
| `ad_domain_fqdn`, `cluster_name`, `lcm_username`, `onprem_domain_join_ou`, `security_groups` | `inventory/group_vars/all.yml`, generated from `infrastructure.yml` | none (required) |
| `lcm_password_key_vault_name`, `lcm_password_secret_name` | generated; the role reads the LCM password from that Key Vault secret on the controller | none |
| `lcm_password`, `domain_admin_password` | run time only (`-e @vault.yml`); only when the file does not reference Key Vault | none |
| `ad_precreate_computer_objects` | `defaults/main.yml` | `false` |
| `ad_security_group_scope` | `defaults/main.yml` | `global` |

No role generates a password, and none is written to a file.

## Example

```bash
ansible-playbook -i inventory/hosts.yml playbooks/01-ad-preparation.yml -e @vault.yml --check --diff   # look first
ansible-playbook -i inventory/hosts.yml playbooks/01-ad-preparation.yml -e @vault.yml
```

Tags: `ad-preparation`, `onprem-readiness` (set by the playbook).
