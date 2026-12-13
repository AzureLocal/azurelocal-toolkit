# Role: syslog-receiver

Syslog and SNMP trap receiver for network devices on a Linux host. **Parked: out of scope (registry class d). No playbook runs this role.**

## Variables

`defaults/main.yml`: `syslog_port`, `snmp_port`, `snmp_trap_port`, `syslog_log_root`, `syslog_snmp_disable_authorization`. The SNMP community (`syslog_snmp_community`) has no default: pass it from Ansible Vault at run time.

## Example

There is none: no playbook includes the role. Write a play that targets one Linux host with `roles: [syslog-receiver]` and run it with `--check --diff` first.
