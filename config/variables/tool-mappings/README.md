# Tool mappings

The variables of the tools that live outside this repository (azurelocal-ztp, azurelocal-sonar, azurelocal-ranger, azurelocal-loadtools, azurelocal-draftsman, azurelocal-trailwright, azurelocal-surveyor, azurelocal-beacon, azurelocal-s2d-cartographer, azurelocal-copilot) are registered in the master registry under `tools.<tool>.<kind>.<group>.<name>`. These CSVs map each name, as the tool writes it, to its registry path:

| File | Tool | Rows |
| --- | --- | --- |
| `ztp.csv` | azurelocal-ztp: script parameters, `ztp-provisioning.json` and OEM config keys, handoff schema 2 fields, state fields, secret names, environment variables, the inputs and variables of its example pipelines | one per variable |
| `sonar.csv` | azurelocal-sonar: `Config.ps1` keys, command parameters, event fields (its own and those of the feeds it reads), state fields, secret names, environment variables | one per variable |
| `ranger.csv` | azurelocal-ranger: configuration keys, WAF rule tunables, command parameters, environment variables | one per variable |
| `loadtools.csv` | azurelocal-loadtools: `variables.yml`, cluster, profile and alert rule files, script parameters, pipeline, Bicep and Ansible variables | one per variable |
| `draftsman.csv` | azurelocal-draftsman: URL parameters and `VITE_BASE` | one per variable |
| `trailwright.csv` | azurelocal-trailwright: the parameters of `docs/examples/ConvertTo-AsBuiltSnapshot.ps1` and `validate-exports.ps1`, environment variables | one per variable |
| `surveyor.csv` | azurelocal-surveyor: the fields of its sizing handoff | one per variable |
| `beacon.csv` | azurelocal-beacon: `validation-config.json` and `unattended.json` keys, script parameters, environment variables | one per variable |
| `s2d_cartographer.csv` | azurelocal-s2d-cartographer: command parameters, the weights and thresholds of `config/health-checks.json` | one per variable |
| `copilot.csv` | azurelocal-copilot: `variables.yml` keys, the parameters of its deployment script and of its ARM template | one per variable |

Columns: `tool`, `kind`, `group` (the script, file or feed), `name`, `registry_path`, `read_at` (where the tool reads it).

A variable that is also a key of `infrastructure.yml` is registered once, at its `infrastructure.yml` path (`nodes[].bmc.ip_address`), not here.

The files are generated from the registry: `./config/variables/scripts/New-ToolMapping.ps1` (`-Check` compares). `tests/variables/ToolRegistry.Tests.ps1` fails when a file is out of date or names a path the registry lacks.

A new name in a tool is added to the registry first, then the tool uses it. To check a tool's checkout for parameters the registry does not know:

```powershell
./config/variables/scripts/Test-ToolParameterRegistration.ps1 -Tool ztp -Root D:\git\azurelocal\azurelocal-ztp
```

The test suite runs that check against every checkout it finds: next to the toolkit, or where `AZL_<TOOL>_REPO` points (`AZL_ZTP_REPO`, `AZL_SONAR_REPO`, ...). A tool with no checkout is skipped with a message.

azurelocal-monitoring has no file here: it holds no code. The tool id `monitoring` in the registry is azurelocal-sonar.
