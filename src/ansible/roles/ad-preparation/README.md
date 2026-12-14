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

## Official modules

| Task | Module (collection, version) | Documentation |
| --- | --- | --- |
| Conditional forwarders of the Azure Arc zones | `ansible.windows.win_dns_zone` with `type: forwarder` (ansible.windows 3.9.2) | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_dns_zone_module.html> |
| Security groups, members, computer objects | `microsoft.ad.group`, `microsoft.ad.computer` (microsoft.ad 1.12.1) | <https://docs.ansible.com/projects/ansible/latest/collections/microsoft/ad/index.html> |

`win_dns_zone` creates the same zone as before. For `type: forwarder` its code (read in ansible.windows 3.9.2, `plugins/modules/win_dns_zone.ps1`) calls `Add-DnsServerConditionalForwarderZone -Name <zone> -MasterServers <ips>`, the cmdlet the earlier task called (<https://learn.microsoft.com/powershell/module/dnsserver/add-dnsserverconditionalforwarderzone>). The role leaves `replication` unset, and the module then passes no `-ReplicationScope` and no zone file, so the zone has the replication scope the cmdlet gives without the parameter, exactly as the earlier task. A zone that exists already has its forwarder addresses set to `azure_dns_forwarder_ip` (the earlier task skipped an existing zone). The module supports check mode.

Kept as PowerShell: the OU and the LCM user (`New-HciAdObjectsPreCreation`, the route Microsoft Learn documents, which also sets the delegated permissions that `microsoft.ad.ou` and `microsoft.ad.user` do not).
