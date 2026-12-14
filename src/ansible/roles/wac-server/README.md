# Role: wac-server

Windows Admin Center install (download, silent install, verify the service). **Deferred: out of scope (registry class d). No playbook runs this role** and it is not part of the Implementation guide's on-premises tasks. It is kept for later use.

## Variables

All in `defaults/main.yml`: `wac_port`, `wac_download_url`, `wac_installer_path`, `wac_log_path`, `wac_ssl_certificate_option` (`generate` or `existing`), `wac_service_name`.

## Example

There is none: no playbook includes the role. To try it, write a play that targets one management host with `roles: [wac-server]` and run it with `--check --diff` first.

## Official modules

The download, install and service tasks use `ansible.windows.win_get_url`, `win_package` and `win_service`. The readiness probe uses `ansible.windows.win_uri` (<https://docs.ansible.com/projects/ansible/latest/collections/ansible/windows/win_uri_module.html>) with retries. The Kerberos constrained delegation task stays PowerShell: `microsoft.ad.computer` sets the principals a computer accepts delegation from (`delegates`), not `msDS-AllowedToDelegateTo` or protocol transition (`TrustedToAuthForDelegation`).
