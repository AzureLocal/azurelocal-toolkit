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

The four variables are the role defaults in `defaults/main.yml` and are registered in `tools.ansible.variables` of the master registry (`config/variables/schema/master-registry.yaml`); `meta/argument_specs.yml` describes them for `ansible-doc`. Only `azurelocal_bios_idrac_validation_infrastructure_file` has no default and must be passed at run time (`-e`).

## Example

The names below are fictional.

```bash
cd src/ansible
ansible-playbook playbooks/06-bios-idrac-validation.yml \
  -e azurelocal_bios_idrac_validation_infrastructure_file=/srv/azurelocal/infrastructure.yml --check --diff
```

Tags: `bios-idrac-validation`, `hardware-provisioning` (set by `playbooks/06-bios-idrac-validation.yml`).

## Could this check be Ansible modules? (evaluation, not run against any BMC)

The check reads the BIOS attributes and the iDRAC attributes of each node through the Redfish API and compares them with the baseline. Dell publishes
the collection `dellemc.openmanage` with iDRAC modules. Facts checked on 2026-12-14:

- Galaxy: <https://galaxy.ansible.com/dellemc/openmanage>, latest 11.0.0 (released 2026-09-29), not deprecated, authors with Dell addresses, source
  <https://github.com/dell/dellemc-openmanage-ansible-modules>.
- Certification: the collection README states "As Red Hat Ansible Certified Content, this collection is entitled to support through the Ansible
  Automation Platform (AAP)". It links the Automation Hub page <https://console.redhat.com/ansible/automation-hub/repo/published/dellemc/openmanage>.
  I could not open that page (it needs a Red Hat sign-in), so the certified listing itself is **unverified**; the README claim is verified.
- Modules in 11.0.0 that map to this role: `idrac_bios` (BIOS attributes), `idrac_attributes` (iDRAC attributes), `idrac_bios_registry_info`
  (the attribute registry), `idrac_boot`, `idrac_secure_boot`, `idrac_system_info`, `idrac_firmware_info`. `idrac_bios` supports check mode.

Why the wrapper remains for now:

1. **Credentials.** The script reads the BMC login from the Key Vault reference in `infrastructure.yml`. The collection's modules take the iDRAC
   address and login as module arguments, so Ansible would have to hold the BMC password (or a session token from `idrac_session`) in a variable.
   That moves a secret into Ansible, which the repository avoids.
2. **Read only.** A comparison report is the goal. The set modules (`idrac_bios`, `idrac_attributes`) are written to change settings; using them in
   check mode to learn the difference has not been tested here, and a mistake would write to a BMC. The read-only registry and info modules do not
   return the current attribute values the same way the script does. Unverified.
3. **Baseline.** The desired values come from `infrastructure.yml` and the OEM baseline files the script already merges per node. Rebuilding that
   as a loop over inventory hosts is possible but is a rewrite, and the script has its own tests.
4. **Platform.** The nodes may not be Dell. The Redfish script takes the OEM from the file; `dellemc.openmanage` covers Dell only.

If the owner wants a module-based check later, the smallest safe step is a Dell-only role that uses `idrac_system_info` and `idrac_bios_registry_info`
for read-only facts and keeps the compare in the script. Needs a live iDRAC to validate; not done here.
