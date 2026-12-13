# Role: azurelocal_bios_idrac_validation

Read-only check of the BIOS and BMC settings of every node against the baseline (Part 4, Phase 1, task 04, "BIOS and iDRAC settings validation"). It starts `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-04-bios-and-idrac-settings-validation/powershell/Test-BiosIdracSettings.ps1` with PowerShell 7 on the runner, in the same way as `azurelocal_os_configuration`: **the engine stays PowerShell**. The BMCs are not Ansible hosts. The script reads the BMC addresses, the BMC login reference (a Key Vault secret or another reference) and the desired settings from `infrastructure.yml`, so no credential is passed to or stored by Ansible.

The role writes nothing to a BMC, so it runs the same way in check mode. It fails with the script's exit code: 1 a setting differs or a BMC could not be read, 2 the file is not usable. **Remediation (task 05, `Set-BiosIdracSettings.ps1`) is not an Ansible step**: it changes firmware settings and can reset the machine, so it stays a PowerShell step an operator starts after reading the report.

## Variables

| Variable | Required | Meaning |
| --- | --- | --- |
| `azurelocal_bios_idrac_validation_infrastructure_file` | yes | Path of `infrastructure.yml` on the runner |
| `azurelocal_bios_idrac_validation_toolkit_root` | no | Toolkit checkout on the runner; default the checkout the playbook runs from |
| `azurelocal_bios_idrac_validation_pwsh` | no | PowerShell 7 executable, default `pwsh` |
| `azurelocal_bios_idrac_validation_report_root` | no | Folder for `bios-validation-report.json` on the runner, default `/var/tmp/azurelocal-bios-idrac-validation` |

These four variables are not in a `defaults/main.yml` on purpose: a role default needs a registry entry (`tools.ansible.variables`), which is the registry owner's change. Their values are given in `meta/argument_specs.yml`. Registry keys needed to promote them: see `docs/ansible.md`, "Gaps".

## Example

The names below are fictional.

```bash
cd src/ansible
ansible-playbook playbooks/06-bios-idrac-validation.yml \
  -e azurelocal_bios_idrac_validation_infrastructure_file=/srv/azurelocal/infrastructure.yml --check --diff
```

Tags: `bios-idrac-validation`, `hardware-provisioning` (set by `playbooks/06-bios-idrac-validation.yml`).
