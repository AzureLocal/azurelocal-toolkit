# Role: domain-controller

Promotes a management VM to a domain controller (Part 2, Phase 4, VM configuration): installs AD DS, promotes it as a new forest or a replica, and sets the DNS forwarders. Run by `playbooks/05-management-vms.yml` on `domain_controllers` (`serial: 1`).

## Variables

| Variable | Source | Default |
| --- | --- | --- |
| `dc_promotion_mode` (`new_forest` or `replica`), `dc_dsrm_key_vault_name`, `dc_dsrm_secret_name`, `vm_deploy_target` | `inventory/host_vars/<host>.yml`, generated from `landing_zone.virtual_machines[]` | none |
| `ad_domain_fqdn`, `ad_netbios_name`, `domain_admin_username` | `inventory/group_vars/all.yml`, generated | none (required) |
| `dc_dsrm_password`, `domain_admin_password` | run time only (`-e @vault.yml`); the DSRM password is otherwise read from Key Vault | none |
| `dc_forest_functional_level`, `dc_domain_functional_level` | `defaults/main.yml` | `WinThreshold` |
| `dc_dns_forwarders`, `dc_install_dns`, `dc_database_path`, `dc_log_path`, `dc_sysvol_path`, `dc_reboot_timeout` | `defaults/main.yml` | see the file |

## Example

```bash
ansible-playbook -i inventory/hosts.yml playbooks/05-management-vms.yml -e @vault.yml --check --diff
ansible-playbook -i inventory/hosts.yml playbooks/05-management-vms.yml -e @vault.yml
```

Tags: set by the playbook.

## Official modules

Feature install, promotion and reboot use `ansible.windows.win_feature`, `microsoft.ad.domain`, `microsoft.ad.domain_controller` and `ansible.windows.win_reboot`. Kept as PowerShell, with the reason:

- DNS server forwarders (`Set-DnsServerForwarder`): no module sets the forwarders of a DNS server (`ansible.windows.win_dns_client` sets the servers a client uses, `win_dns_zone` manages zones).
- The wait after promotion (`Get-ADDomainController -Identity $env:COMPUTERNAME`): `microsoft.ad.object_info` could query the computer object, but the inventory name is not guaranteed to be the computer name, and the cmdlet also proves the domain controller role.
