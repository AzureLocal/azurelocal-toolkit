# Role: syslog-receiver

Syslog and SNMP trap receiver for network devices on a Linux host. **Parked: out of scope (registry class d). No playbook runs this role.**

## Variables

`defaults/main.yml`: `syslog_port`, `snmp_port`, `snmp_trap_port`, `syslog_log_root`, `syslog_snmp_disable_authorization`. The SNMP community (`syslog_snmp_community`) has no default: pass it from Ansible Vault at run time.

## Example

There is none: no playbook includes the role. Write a play that targets one Linux host with `roles: [syslog-receiver]` and run it with `--check --diff` first.

## Official modules

| Task | Module (collection, version) | Documentation |
| --- | --- | --- |
| Windows firewall rules for the syslog and SNMP UDP ports | `ansible.windows.win_firewall_rule` (ansible.windows 3.9.2) | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_firewall_rule_module.html> |
| Windows Event Collector quick configuration (`wecutil qc /q`) | `ansible.windows.win_command` (no module for wecutil exists) | <https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_command_module.html> |

`win_firewall_rule` creates an inbound allow rule per port; with `profiles` unset it applies to the domain, private and public profiles, as `New-NetFirewallRule` did. The rule is idempotent: the earlier script hid a duplicate rule with `-ErrorAction SilentlyContinue`. The Linux tasks already use `ansible.builtin` modules.
