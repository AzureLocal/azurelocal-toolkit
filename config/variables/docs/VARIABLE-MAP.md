# Variable map: what variable goes where

**This page is generated. Do not edit it.** It is built from the master registry ([`master-registry.yaml`](../schema/master-registry.yaml), the only master of every variable) and from a scan of the code that reads the variables. Because it is generated, it cannot drift: a test regenerates it and fails when the committed copy differs.

```powershell
./config/variables/scripts/New-VariableMap.ps1           # regenerate (rescans the toolkit; ZTP, Sonar and Trailwright from the committed snapshot)
./config/variables/scripts/New-VariableMap.ps1 -RescanExternal   # also rescan the ZTP, Sonar and Trailwright checkouts, refreshing the snapshot
./config/variables/scripts/New-VariableMap.ps1 -Check    # exit 1 when a committed file is out of date (the tests run this)
```

The machine-readable copy, one row per variable with every column, is [`reports/variable-map.csv`](../reports/variable-map.csv). This page shows the variables of `infrastructure.yml` in full; the variables owned by a tool and the older variables-file sections are summarised (their rows are in the CSV). The diagram of the same flow is [`variable-flow.drawio`](diagrams/variable-flow.drawio) ([PNG](diagrams/variable-flow.png)).

Registry version 5.0.94. Sources of the scan: toolkit (this repository), sonar d1b7423, trailwright 7e058b9, ztp 5b75c9a.

## In numbers

| | Variables | read | read as part | validated only | placeholder | deprecated |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Keys of infrastructure.yml | 835 | 556 | 77 | 10 | 190 | 2 |
| Owned by a tool (`tools.*`) | 5363 | 5160 | 0 | 0 | 203 | 0 |
| Older variables-file sections | 1373 | 2 | 11 | 0 | 1350 | 10 |
| All registry leaves | 7571 | 5718 | 88 | 10 | 1743 | 12 |

A "leaf" is a registry variable with no variable below it (`nodes[].name`, not `nodes`). Status: **read**: a tool names the key in code; **read as part**: no tool names it, but one reads the section or list that holds it; **validated only**: only the validator names it; **placeholder**: documented in the registry, no tool in the scan reads it; **deprecated**: kept for compatibility (`replaced_by` says what replaces it). For a tool-owned variable, read means the registry points at the code that reads or writes it.

## How to read the rows

| Column | Meaning |
| --- | --- |
| Provided by | Who gives the key its value. **operator by hand**: you write it. **Trailwright questionnaire**: a question in Trailwright's catalog writes it. **Dell/Redfish discovery**: `ConvertTo-AzlDiscoveryProposal` writes it into the proposal (you review it; `Get-AzlDiscoveryChange` can apply some on request). **Key Vault reference**: the file holds a secret reference (`keyvault://<vault>/<secret>`, or the `env://`, `file://` or `command://` form), never the secret. **default**: the registry has a default for when the key is left out. Values that no person gives (the ZTP handoff, the OS configuration report) are in the ARM table below, because they feed the ARM parameters, not the file. |
| Tools | The tools that read the key (registry `used_by`; Trailwright writes it): the ids in `_tool_catalog` of the registry, for example `ztp` (azurelocal-ztp), `monitoring` (azurelocal-sonar), `os_configuration`, `deployment`, `cicd_infra`, `discovery`, `trailwright`, `ranger`. Each tool with keys has a generated template, a subset of the master file ([templates/tools](../templates/tools)). |
| Read by | The tools whose code reads the key by name (`chain` or `literal` in the scan, see Limits). In parentheses, a key that is read only as part of a section: `(part: tool)`. |
| Becomes | What the key turns into downstream: **ARM** template parameter, **OS** configuration step, **Sonar** configuration key, **Gate** pre-cluster verification check id. A leading `~` means the parameter or step is built from the whole parent section or list that holds the key. |

## By phase: Design, Discovery, ZTP, OS configuration, Pre-cluster verification, ARM Validate/Deploy, Sonar

The master `infrastructure.yml` is the one file every phase reads. Each phase reads its own part (its tool template); nobody edits a tool template by hand.

| Phase | Tool | Keys of infrastructure.yml it reads or fills | Sections | Tool id | Hands on |
| --- | --- | ---: | --- | --- | --- |
| Design | Trailwright | 139 | azure, cluster, devops, disconnected, environment, hardware, identity, landing_zone, networking, nodes, operations, provisioning, scenario, sdn, security, site, storage | any (it writes the whole file) | infrastructure.yml (Trailwright exports it) |
| Discovery | Get-HardwareInventory.ps1, Invoke-HardwareDiscovery.ps1 | 39 | azure, hardware, identity, nodes, scenario | discovery | a proposal for nodes[] (serial number, ports, MACs), reviewed by you |
| ZTP | azurelocal-ztp | 85 | _metadata, azure, hardware, key_vaults, networking, nodes, provisioning, scenario, site | ztp | ztp-handoff.json (Arc machine IDs, installed build, management address verified), ztp-events.jsonl |
| OS configuration | Set-AzureLocalNodeConfiguration.ps1, Invoke-AzureLocalOsConfiguration.ps1 | 95 | _metadata, azure, cluster, deployment, hardware, identity, networking, nodes, os_configuration, provisioning, scenario, site, storage | os_configuration | the OS configuration report (ports and OS adapter names by MAC, SAN disks), os-configuration-events.jsonl |
| Pre-cluster verification | AzlPreClusterVerification.psm1 | 76 | azure, cluster, deployment, hardware, identity, key_vaults, networking, nodes, provisioning, scenario, storage | deployment | the verification report (verdict and check results), precluster-verification-events.jsonl |
| ARM Validate/Deploy | Invoke-AzureLocalArmDeployment.ps1 (New-AzlArmParameterSet) | 98 | _metadata, azure, cluster, deployment, hardware, identity, key_vaults, networking, nodes, scenario, security, storage | deployment | deploymentParameters.json (the ARM parameters), arm-deployment-events.jsonl, the deployment on Azure |
| Sonar | azurelocal-sonar | 19 | _metadata, azure, cluster, identity, nodes, provisioning, scenario | monitoring | a live view; reads the feeds above |
| Outside the flow | cicd-infra, validator, helpers, legacy scripts | 419 | _metadata, azure, cluster, deployment, devops, hardware, identity, key_vaults, landing_zone, network_devices, networking, nodes, operations, provisioning, scenario, sdn, secrets, security, site, storage, tags | cicd_infra | CI/CD runners, the validator, shared helpers and the older numbered deploy scripts |

### Which section is read in which phase (number of keys)

| Section | Design | Discovery | ZTP | OS configuration | Pre-cluster verification | ARM Validate/Deploy | Sonar | Outside the flow |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `site` | 5 |  | 3 | 1 |  |  |  | 1 |
| `environment` | 4 |  |  |  |  |  |  |  |
| `tags` |  |  |  |  |  |  |  | 1 |
| `identity` | 11 | 3 |  | 16 | 16 | 9 | 4 | 25 |
| `networking` | 22 |  | 9 | 12 | 29 | 20 |  | 44 |
| `security` | 1 |  |  |  |  | 11 |  | 11 |
| `operations` | 13 |  |  |  |  |  |  | 21 |
| `devops` | 4 |  |  |  |  |  |  | 79 |
| `scenario` | 9 | 1 | 2 | 6 | 7 | 6 | 2 | 9 |
| `azure` | 8 | 1 | 5 | 4 | 5 | 6 | 3 | 21 |
| `key_vaults` |  |  | 1 |  | 3 | 3 |  | 3 |
| `management_vm` |  |  |  |  |  |  |  |  |
| `secrets` |  |  |  |  |  |  |  | 5 |
| `cluster` | 9 |  |  | 1 | 1 | 11 | 1 | 7 |
| `deployment` |  |  |  | 1 | 1 | 1 |  | 3 |
| `nodes` | 10 | 19 | 27 | 17 | 6 | 7 | 6 | 22 |
| `hardware` | 20 | 15 | 6 | 6 | 4 | 8 |  | 18 |
| `storage` | 4 |  |  | 19 | 3 | 15 |  | 32 |
| `sdn` | 1 |  |  |  |  |  |  | 5 |
| `provisioning` | 9 |  | 31 | 1 | 1 |  | 2 | 6 |
| `os_configuration` |  |  |  | 10 |  |  |  |  |
| `disconnected` | 8 |  |  |  |  |  |  |  |
| `network_devices` |  |  |  |  |  |  |  | 16 |
| `landing_zone` | 1 |  |  |  |  |  |  | 88 |
| `extensions` |  |  |  |  |  |  |  |  |
| `_metadata` |  |  | 1 | 1 |  | 1 | 1 | 2 |

### Keys that three or more phases read (67)

These are the keys to get right first: a wrong value reaches every phase that reads it.

`site.time_zone`, `identity.active_directory.domain_fqdn`, `identity.active_directory.netbios_name`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.active_directory.domain_controllers`, `identity.local_admin.username`, `identity.local_admin.password`, `identity.local_identity.dns_server_config`, `identity.local_identity.dns_zone`, `identity.local_identity.dns_forwarders`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.use_dhcp`, `networking.management.infrastructure_pool.start`, `networking.management.infrastructure_pool.end`, `networking.ntp_servers`, `networking.storage.auto_ip`, `networking.outbound.proxy.url`, `networking.outbound.proxy.bypass`, `networking.outbound.arc_gateway.name`, `scenario.identity`, `scenario.storage_architecture`, `scenario.storage_connectivity`, `scenario.connectivity`, `scenario.cloud`, `scenario.outbound_path`, `scenario.os_install`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.hci_resource_provider_object_id`, `key_vaults[].name`, `cluster.name`, `deployment.solution_version`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].management.mac_address`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].network_adapters[].ip_address`, `nodes[].serial_number`, `nodes[].bmc.ip_address`, `nodes[].storage_ips`, `nodes[].arc_machine_name`, `nodes[].maintenance_address`, `hardware.vendor`, `hardware.model`, `hardware.cpu_cores`, `hardware.memory_gib`, `hardware.bmc.username`, `hardware.bmc.password`, `hardware.sbe.bundle_path`, `hardware.sbe.requirement`, `hardware.sbe.source_path`, `storage.san.type`, `storage.san.infra_volume_lun_id`, `storage.san.performance_history_lun_id`, `provisioning.os_version`, `provisioning.simplified.site_name`, `_metadata.schema_version`

## By tool: the variables it reads and writes

Reads are keys of `infrastructure.yml` the code names (from the scan). Writes are what the tool puts into the file or into a handoff. "Owns" is the number of variables the registry lists for the tool itself (`tools.<tool>.*`: parameters, settings, events, secrets).

| Tool | Phase | Reads (keys) | Writes or fills (keys) | Owns (tool variables) |
| --- | --- | ---: | ---: | ---: |
| trailwright | Design | 0 | 139 | 0 |
| discovery | Discovery | 30 | 15 | 152 |
| ztp | ZTP | 85 | 0 | 844 |
| os-configuration | OS configuration | 95 | 0 | 283 |
| pre-cluster-verification | Pre-cluster verification | 76 | 0 | 0 |
| arm-deployment | ARM Validate/Deploy | 98 | 0 | 1233 |
| sonar | Sonar | 19 | 0 | 268 |
| cicd-infra | Outside the flow | 95 | 0 | 1004 |
| infrastructure-helpers | Outside the flow | 52 | 0 | 0 |
| validator | Outside the flow | 133 | 0 | 0 |
| toolkit-legacy-scripts | Outside the flow | 300 | 0 | 0 |

### trailwright

**Writes or fills (139):**
`site.code`, `site.location`, `site.name`, `site.customer`, `site.time_zone`, `environment.name`, `environment.type`, `environment.owner`, `environment.description`, `identity.active_directory.domain_fqdn`, `identity.active_directory.netbios_name`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.active_directory.domain_controllers`, `identity.local_admin.username`, `identity.local_admin.password`, `identity.local_identity.dns_server_config`, `identity.local_identity.dns_zone`, `identity.local_identity.dns_forwarders`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.ip_assignment`, `networking.management.use_dhcp`, `networking.management.infrastructure_pool.start`, `networking.management.infrastructure_pool.end`, `networking.oob.subnet`, `networking.oob.gateway`, `networking.ntp_servers`, `networking.storage.auto_ip`, `networking.storage.switchless_links`, `networking.storage.tor_switches`, `networking.storage.layout`, `networking.outbound.proxy.url`, `networking.outbound.proxy.bypass`, `networking.outbound.arc_gateway.name`, `networking.outbound.private_path.transport`, `networking.outbound.private_path.virtual_network`, `networking.outbound.private_path.firewall_private_ip`, `networking.outbound.private_path.firewall_port`, `security.level`, `operations.monitoring.enabled`, `operations.monitoring.log_analytics_workspace`, `operations.monitoring.workspace_resource_group`, `operations.update_method`, `operations.backup.enabled`, `operations.backup.approach`, `operations.backup.solution`, `operations.disaster_recovery.method`, `operations.disaster_recovery.recovery_vault`, `operations.disaster_recovery.target_rto_minutes`, `operations.disaster_recovery.target_rpo_minutes`, `operations.notifications.emails`, `operations.licensing.azure_hybrid_benefit`, `devops.platform`, `devops.organization`, `devops.runner.name`, `devops.runner.type`, `scenario.identity`, `scenario.storage_architecture`, `scenario.storage_connectivity`, `scenario.topology`, `scenario.connectivity`, `scenario.cloud`, `scenario.outbound_path`, `scenario.os_install`, `scenario.deploy_method`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.hci_resource_provider_object_id`, `azure.custom_location`, `azure.automation_identity.type`, `azure.automation_identity.name`, `cluster.name`, `cluster.naming_prefix`, `cluster.deployment_mode`, `cluster.witness.type`, `cluster.witness.storage_account`, `cluster.witness.path`, `cluster.key_vault.name`, `cluster.key_vault.create_new`, `cluster.diagnostics.storage_account`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].management.mac_address`, `nodes[].serial_number`, `nodes[].bmc.ip_address`, `nodes[].rack`, `nodes[].rack_position`, `nodes[].zone`, `nodes[].storage_ips`, `nodes[].arc_machine_name`, `hardware.vendor`, `hardware.model`, `hardware.cpu_cores`, `hardware.memory_gib`, `hardware.gpu.enabled`, `hardware.gpu.model`, `hardware.bmc.username`, `hardware.bmc.password`, `hardware.sbe.version`, `hardware.sbe.bundle_path`, `hardware.sbe.requirement`, `hardware.sbe.not_applicable_reason`, `hardware.sbe.source_path`, `hardware.sbe.source_username`, `hardware.sbe.source_password`, `hardware.sbe.package_sha256`, `hardware.sbe.package_size_bytes`, `hardware.sbe.delivery`, `hardware.sbe.node_pull_url`, `hardware.sbe.allow_unvalidated`, `storage.configuration_mode`, `storage.san.type`, `storage.san.infra_volume_lun_id`, `storage.san.performance_history_lun_id`, `sdn.enabled`, `provisioning.os_version`, `provisioning.iso.image_source`, `provisioning.simplified.site_name`, `provisioning.simplified.maintenance_iso`, `provisioning.simplified.admin.username`, `provisioning.simplified.admin.password`, `provisioning.simplified.media_share.name`, `provisioning.simplified.media_share.host`, `provisioning.simplified.media_share.host_adapter`, `disconnected.role`, `disconnected.domain_suffix`, `disconnected.ingress.ip_address`, `disconnected.management.ip_address`, `disconnected.dns_server`, `disconnected.identity.authority`, `disconnected.identity.ldap_server`, `disconnected.internal_ca`, `landing_zone.log_analytics.name`

### discovery

**Writes or fills (15):**
`nodes[].name`, `nodes[].management.mac_address`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].slot`, `nodes[].network_adapters[].port_index`, `nodes[].network_adapters[].vendor`, `nodes[].network_adapters[].model`, `nodes[].network_adapters[].speed_gbps`, `nodes[].network_adapters[].rdma`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].serial_number`, `nodes[].bmc.mac_address`, `nodes[].bmc.type`

**Reads (30):**
`identity.active_directory.domain_fqdn`, `identity.active_directory.ou_path`, `identity.active_directory.domain_controllers`, `scenario.identity`, `azure.tenant_id`, `nodes[].name`, `nodes[].management.mac_address`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].roles`, `nodes[].serial_number`, `nodes[].bmc.ip_address`, `nodes[].bmc.type`, `nodes[].bmc.username`, `nodes[].bmc.password`, `nodes[].bios.*`, `hardware.vendor`, `hardware.model`, `hardware.cpu_cores`, `hardware.memory_gib`, `hardware.gpu.enabled`, `hardware.gpu.model`, `hardware.gpu.count_per_node`, `hardware.bmc.username`, `hardware.bmc.password`, `hardware.bmc.verify_certificate`, `hardware.inventory.output_directory`, `hardware.inventory.file_name_prefix`, `hardware.inventory.format`, `hardware.inventory.timeout_seconds`, `hardware.bios.*`

Where in the code (file, function, keys read by name; 14 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/redfish/AzlRedfishInventory.psm1` | `Compare-AzlHardwarePlan` | 10 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-02-hardware-discovery-via-dell-redfish-api/powershell/Get-HardwareInventory.ps1` | `(script)` | 5 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-04-bios-and-idrac-settings-validation/powershell/Test-BiosIdracSettings.ps1` | `(script)` | 5 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-05-bios-and-idrac-settings-remediation/powershell/Set-BiosIdracSettings.ps1` | `(script)` | 5 |
| `scripts/common/discovery/Get-OnPremInventory.ps1` | `(script)` | 4 |
| `scripts/common/redfish/AzlRedfishCore.psm1` | `Resolve-AzlBmcCredential` | 4 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-02-hardware-discovery-via-dell-redfish-api/powershell/Invoke-HardwareDiscovery.ps1` | `(script)` | 4 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-02-hardware-discovery-via-dell-redfish-api/powershell/Invoke-HardwareDiscovery.ps1` | `Get-ExistingManagementMac` | 3 |
| `scripts/common/idrac-management/Enable-IdracVnc.ps1` | `(script)` | 2 |
| `scripts/common/redfish/AzlRedfishInventory.psm1` | `Get-AzlHardwareSymmetry` | 2 |
| `scripts/deploy/04-cluster-deployment/phase-01-hardware-provisioning/task-02-hardware-discovery-via-dell-redfish-api/powershell/Update-InfrastructureYml-FromDiscovery.ps1` | `(script)` | 2 |
| `scripts/common/discovery/Inventory-AzureTenant.ps1` | `(script)` | 1 |

### ztp

**Reads (85):**
`site.code`, `site.name`, `site.time_zone`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.ip_assignment`, `networking.management.provisioning_network`, `networking.management.static_method`, `networking.outbound.proxy.url`, `networking.outbound.proxy.bypass`, `scenario.outbound_path`, `scenario.os_install`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.hci_resource_provider_object_id`, `key_vaults[].name`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].management.mac_address`, `nodes[].management.adapter_name`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].slot`, `nodes[].network_adapters[].model`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].network_adapters[].ip_address`, `nodes[].network_adapters[].vlan_id`, `nodes[].network_adapters[].vlan_mode`, `nodes[].serial_number`, `nodes[].bmc.ip_address`, `nodes[].bmc.username`, `nodes[].bmc.password`, `nodes[].rack_position`, `nodes[].arc_machine_name`, `nodes[].arc_resource_name`, `nodes[].maintenance_address`, `nodes[].san.hbas[].slot`, `nodes[].san.hbas[].type`, `nodes[].san.hbas[].bios_attribute`, `nodes[].san.hbas[].bios_disabled_value`, `nodes[].san.hbas[].bios_enabled_value`, `nodes[].san.hbas[].model`, `hardware.vendor`, `hardware.model`, `hardware.bmc.username`, `hardware.bmc.password`, `hardware.bmc.rfs_write_attribute`, `hardware.bmc.verify_certificate`, `provisioning.os_version`, `provisioning.simplified.site_name`, `provisioning.simplified.subscription_id`, `provisioning.simplified.resource_group`, `provisioning.simplified.maintenance_iso`, `provisioning.simplified.admin.username`, `provisioning.simplified.admin.password`, `provisioning.simplified.maintenance_password`, `provisioning.simplified.media_share.name`, `provisioning.simplified.media_share.host`, `provisioning.simplified.media_share.host_adapter`, `provisioning.simplified.media_share.account_name`, `provisioning.simplified.media_share.keep`, `provisioning.simplified.media_path`, `provisioning.simplified.evidence_path`, `provisioning.simplified.isolate_san_adapters`, `provisioning.simplified.enable_embedded_nics`, `provisioning.simplified.create_resource_group`, `provisioning.simplified.configuration_name`, `provisioning.simplified.managed_resource_group_name`, `provisioning.simplified.apply_site_settings`, `provisioning.simplified.use_key_vault_configuration`, `provisioning.simplified.assign_provisioning_roles`, `provisioning.simplified.assign_hci_rp_role`, `provisioning.simplified.network_kind`, `provisioning.simplified.site_mode`, `provisioning.simplified.deployment_name`, `provisioning.simplified.skip_azure_check`, `provisioning.simplified.include_preview`, `provisioning.simplified.max_train`, `provisioning.simplified.retry_provision_os`, `_metadata.schema_version`

Where in the code (file, function, keys read by name; 18 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `ConvertFrom-ZtpInfrastructureV5` | 70 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `ConvertTo-ZtpSchema5Message` | 21 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Get-ZtpDerivedBios` | 12 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Get-ZtpV5ManagementPort` | 12 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Test-ZtpInfrastructureV5` | 9 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Get-ZtpEnvironmentPort` | 7 |
| `scripts/simplified-provisioning/ZtpBmcTool.Common.ps1` | `Read-ZtpBmcToolInput` | 2 |
| `scripts/simplified-provisioning/ZtpBmcTool.Common.ps1` | `Resolve-ZtpBmcToolCredential` | 2 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Get-ZtpManagementDhcp` | 2 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Get-ZtpRfsWriteAttribute` | 2 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Test-ZtpEnvironment` | 2 |
| `scripts/simplified-provisioning/ZtpEnvironment.Common.ps1` | `Test-ZtpProvisioningDhcpPort` | 2 |

### os-configuration

**Reads (95):**
`site.time_zone`, `identity.active_directory.domain_fqdn`, `identity.active_directory.netbios_name`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.active_directory.domain_join_account.username`, `identity.active_directory.domain_join_account.password`, `identity.active_directory.local_admin_members`, `identity.active_directory.join_options.node_placement`, `identity.active_directory.join_options.join_timing`, `identity.active_directory.join_options.allow_ou_move`, `identity.active_directory.domain_controllers`, `identity.active_directory.security_groups[].name`, `identity.active_directory.security_groups[].purpose`, `identity.local_admin.username`, `identity.local_admin.password`, `networking.management.subnet`, `networking.oob.subnet`, `networking.ntp_servers`, `networking.intents[].traffic`, `networking.intents[].adapters`, `networking.outbound.proxy.url`, `networking.outbound.proxy.bypass`, `networking.outbound.arc_gateway.name`, `networking.outbound.arc_gateway.resource_group`, `networking.outbound.private_path.firewall_private_ip`, `networking.outbound.private_path.firewall_port`, `networking.outbound.private_path.proxy_bypass`, `scenario.identity`, `scenario.storage_architecture`, `scenario.cloud`, `scenario.outbound_path`, `scenario.os_install`, `scenario.environment_class`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `cluster.name`, `deployment.solution_version`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].pci_location.bus`, `nodes[].network_adapters[].pci_location.device`, `nodes[].network_adapters[].pci_location.function`, `nodes[].network_adapters[].os_name_override`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].network_adapters[].ip_address`, `nodes[].network_adapters[].prefix_length`, `nodes[].network_adapters[].vlan_id`, `nodes[].network_adapters[].vlan_mode`, `nodes[].maintenance_address`, `nodes[].san.hbas[].ports[].wwpn`, `nodes[].san.initiator_iqn`, `hardware.vendor`, `hardware.sbe.bundle_path`, `hardware.sbe.requirement`, `hardware.sbe.source_path`, `hardware.sbe.delivery`, `hardware.sbe.node_pull_url`, `storage.san.type`, `storage.san.array.vendor`, `storage.san.array.model`, `storage.san.iscsi.targets[].iqn`, `storage.san.iscsi.targets[].portals`, `storage.san.iscsi.targets[].fabric`, `storage.san.iscsi.chap.enabled`, `storage.san.iscsi.jumbo_packet`, `storage.san.iscsi.qos.enabled`, `storage.san.iscsi.qos.priority`, `storage.san.iscsi.networks[].fabric`, `storage.san.iscsi.networks[].vlan_id`, `storage.san.iscsi.networks[].subnet`, `storage.san.iscsi.networks[].next_hop`, `storage.san.infra_volume_lun_id`, `storage.san.performance_history_lun_id`, `storage.san.luns[].name`, `storage.san.luns[].unique_id`, `storage.san.luns[].lun_id`, `provisioning.os_version`, `os_configuration.clear_storage`, `os_configuration.network.confirm_minutes`, `os_configuration.network.stable_seconds`, `os_configuration.remoting.bootstrap_transport`, `os_configuration.remoting.allowed_source_cidrs`, `os_configuration.remoting.allow_any_source`, `os_configuration.remoting.trusted_hosts`, `os_configuration.remoting.use_https`, `os_configuration.remoting.isolation_confirmed`, `os_configuration.remoting.certificate`, `_metadata.schema_version`

Where in the code (file, function, keys read by name; 28 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/node-configuration/AzlNodeConfiguration.psm1` | `Get-AzlNodeSpec` | 44 |
| `scripts/common/node-configuration/AzlDomainJoin.psm1` | `Get-AzlDomainJoinSpec` | 15 |
| `scripts/common/remoting/AzlRemotingProfile.psm1` | `Resolve-AzlRemotingProfile` | 9 |
| `scripts/common/node-configuration/AzlOsConfigurationRun.psm1` | `Invoke-AzlArcRegistration` | 8 |
| `scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Set-AzureLocalNodeConfiguration.ps1` | `(script)` | 8 |
| `scripts/common/node-configuration/AzlOsConfigurationRun.psm1` | `Get-AzlArcRegistrationSetting` | 7 |
| `scripts/common/node-configuration/AzlOsConfigurationRun.psm1` | `Invoke-AzlOsConfiguration` | 7 |
| `scripts/common/remoting/AzlClusterConnection.psm1` | `Resolve-AzlClusterConnection` | 5 |
| `scripts/deploy/04-cluster-deployment/phase-03-os-configuration/task-14-present-san-luns/powershell/Test-SanVisibility.ps1` | `(script)` | 5 |
| `scripts/common/node-configuration/AzlNodeConfiguration.psm1` | `Resolve-AzlSbeDeliveryRoute` | 4 |
| `scripts/common/remoting/AzlRemotingProfile.psm1` | `Get-AzlRemotingNodeAddress` | 4 |
| `scripts/common/node-configuration/AzlOsConfigurationRun.psm1` | `Get-AzlNodeAddressCandidate` | 3 |

### pre-cluster-verification

**Reads (76):**
`identity.active_directory.domain_fqdn`, `identity.active_directory.netbios_name`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.active_directory.join_options.node_placement`, `identity.active_directory.join_options.join_timing`, `identity.active_directory.domain_controllers`, `identity.active_directory.use_gmsa`, `identity.active_directory.dns_secure_dynamic_updates`, `identity.local_admin.username`, `identity.local_admin.username_secret`, `identity.local_admin.password`, `identity.local_identity.dns_server_config`, `identity.local_identity.dns_zone`, `identity.local_identity.dns_forwarders`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.use_dhcp`, `networking.management.infrastructure_pool.start`, `networking.management.infrastructure_pool.end`, `networking.ntp_servers`, `networking.intents[].name`, `networking.intents[].traffic`, `networking.intents[].adapters`, `networking.intents[].overrides.adapter.jumbo_packet`, `networking.intents[].overrides.adapter.network_direct`, `networking.storage.auto_ip`, `networking.storage.networks[].name`, `networking.storage.networks[].adapter`, `networking.storage.networks[].vlan_id`, `networking.storage.networks[].subnet`, `networking.vlans[].name`, `networking.vlans[].id`, `networking.vlans[].subnet`, `networking.vlans[].purpose`, `networking.logical_networks[].name`, `networking.logical_networks[].purpose`, `networking.logical_networks[].vlan_id`, `networking.logical_networks[].address_prefix`, `networking.outbound.proxy.url`, `networking.outbound.arc_gateway.name`, `networking.outbound.arc_gateway.resource_group`, `scenario.identity`, `scenario.storage_architecture`, `scenario.storage_connectivity`, `scenario.connectivity`, `scenario.cloud`, `scenario.outbound_path`, `scenario.os_install`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.hci_resource_provider_object_id`, `key_vaults[].name`, `key_vaults[].subscription_id`, `key_vaults[].resource_group`, `cluster.name`, `deployment.solution_version`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_address`, `nodes[].storage_ips`, `nodes[].maintenance_address`, `hardware.model`, `hardware.cpu_cores`, `hardware.memory_gib`, `hardware.drives.capacity.count`, `storage.san.type`, `storage.san.array.vendor`, `storage.san.array.model`, `provisioning.os_version`

Where in the code (file, function, keys read by name; 38 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/arm-deployment/verification/AzlVerification.Network.psm1` | `Get-AzlVerVlanPlan` | 15 |
| `scripts/common/arm-deployment/verification/AzlVerification.Identity.psm1` | `(script)` | 14 |
| `scripts/common/arm-deployment/verification/AzlVerification.Nodes.psm1` | `Invoke-AzlVerReadinessDefault` | 14 |
| `scripts/common/arm-deployment/AzlPreClusterVerification.psm1` | `New-AzlPclContext` | 9 |
| `scripts/common/arm-deployment/verification/AzlVerification.Network.psm1` | `Get-AzlVerificationCheckDefinition` | 7 |
| `scripts/common/arm-deployment/verification/AzlVerification.Azure.psm1` | `Get-AzlVerifyTarget` | 6 |
| `scripts/common/arm-deployment/verification/AzlVerification.Identity.psm1` | `Get-VfIdLcm` | 6 |
| `scripts/common/arm-deployment/verification/AzlVerification.NodeCommon.psm1` | `Get-AzlVerIntent` | 5 |
| `scripts/common/arm-deployment/verification/AzlVerification.Nodes.psm1` | `Get-AzlVerificationCheckDefinition` | 5 |
| `scripts/common/arm-deployment/AzlPreClusterVerification.psm1` | `Set-AzlPclReadinessCredential` | 4 |
| `scripts/common/arm-deployment/verification/AzlVerification.NodeCommon.psm1` | `Get-AzlVerNodeList` | 4 |
| `scripts/common/arm-deployment/verification/AzlVerification.Azure.psm1` | `Test-AzlVerifyKeyVault` | 3 |

### arm-deployment

**Reads (98):**
`identity.active_directory.domain_fqdn`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.local_admin.username`, `identity.local_admin.password`, `identity.local_identity.dns_server_config`, `identity.local_identity.dns_zone`, `identity.local_identity.dns_forwarders`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.dns_servers`, `networking.management.use_dhcp`, `networking.management.infrastructure_pool.start`, `networking.management.infrastructure_pool.end`, `networking.ntp_servers`, `networking.storage.auto_ip`, `networking.storage.networks[].name`, `networking.storage.networks[].adapter`, `networking.storage.networks[].vlan_id`, `networking.storage.networks[].subnet`, `networking.cluster_network_properties.bandwidth_percentage_smb`, `networking.cluster_network_properties.jumbo_packet`, `networking.cluster_network_properties.priority_cluster`, `networking.cluster_network_properties.priority_smb`, `networking.cluster_networks[].name`, `networking.cluster_networks[].adapter`, `networking.cluster_networks[].vlan_id`, `networking.cluster_networks[].subnet`, `security.level`, `security.drift_control`, `security.credential_guard`, `security.smb_signing`, `security.smb_cluster_encryption`, `security.bitlocker_boot_volume`, `security.bitlocker_data_volumes`, `security.wdac`, `security.telemetry.streaming_data`, `security.telemetry.episodic_data_upload`, `security.telemetry.eu_location`, `scenario.identity`, `scenario.storage_architecture`, `scenario.storage_connectivity`, `scenario.topology`, `scenario.connectivity`, `scenario.cloud`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.hci_resource_provider_object_id`, `azure.custom_location`, `key_vaults[].name`, `key_vaults[].subscription_id`, `key_vaults[].resource_group`, `cluster.name`, `cluster.naming_prefix`, `cluster.deployment_mode`, `cluster.witness.type`, `cluster.witness.storage_account`, `cluster.key_vault.name`, `cluster.key_vault.create_new`, `cluster.key_vault.soft_delete_retention_days`, `cluster.diagnostics.storage_account`, `cluster.diagnostics.logs_retention_days`, `cluster.diagnostics.storage_account_type`, `deployment.solution_version`, `nodes[].name`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].rdma`, `nodes[].network_adapters[].roles`, `nodes[].zone`, `nodes[].storage_ips`, `nodes[].san.initiator_iqn`, `hardware.vendor`, `hardware.sbe.bundle_path`, `hardware.sbe.requirement`, `hardware.sbe.source_path`, `hardware.sbe.partner_properties[].name`, `hardware.sbe.partner_properties[].value`, `hardware.sbe.partner_credentials[].secret_name`, `hardware.sbe.partner_credentials[].secret`, `storage.configuration_mode`, `storage.san.type`, `storage.san.iscsi.targets[].portals`, `storage.san.iscsi.targets[].fabric`, `storage.san.iscsi.chap.enabled`, `storage.san.iscsi.chap.username`, `storage.san.iscsi.chap.secret`, `storage.san.iscsi.chap.mutual`, `storage.san.iscsi.jumbo_packet`, `storage.san.iscsi.networks[].fabric`, `storage.san.iscsi.networks[].vlan_id`, `storage.san.iscsi.networks[].subnet`, `storage.san.iscsi.networks[].next_hop`, `storage.san.infra_volume_lun_id`, `storage.san.performance_history_lun_id`, `_metadata.schema_version`

Where in the code (file, function, keys read by name; 14 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/arm-deployment/AzlArmDeployment.psm1` | `New-AzlArmParameterSet` | 85 |
| `scripts/common/arm-deployment/AzlArmDeployment.psm1` | `Select-AzlArmTemplate` | 6 |
| `scripts/common/arm-deployment/AzlArmDeploymentRun.psm1` | `(script)` | 6 |
| `scripts/common/arm-deployment/AzlArmDeploymentRun.psm1` | `Invoke-AzlArmDeploymentRun` | 6 |
| `scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Invoke-AzureLocalArmDeployment.azcli.ps1` | `(script)` | 6 |
| `scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Invoke-AzureLocalClusterDeployment.ps1` | `(script)` | 6 |
| `scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Test-AzureLocalClusterDeployment.azcli.ps1` | `(script)` | 5 |
| `scripts/common/arm-deployment/AzlArmDeployment.psm1` | `ConvertTo-AzlArmParameterFile` | 3 |
| `scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/New-AzureLocalArmParameters.ps1` | `(script)` | 3 |
| `scripts/common/arm-deployment/AzlArmDeployment.psm1` | `Resolve-AzlAdapterName` | 2 |
| `scripts/common/arm-deployment/AzlArmDeploymentRun.psm1` | `Resolve-AzlArmSbeCatalogFile` | 2 |
| `scripts/common/arm-deployment/AzlArmDeploymentRun.psm1` | `Get-AzlArmArcMachineCached` | 1 |

### sonar

**Reads (19):**
`identity.active_directory.netbios_name`, `identity.active_directory.domain_join_account.username`, `identity.active_directory.domain_join_account.password`, `identity.local_admin.username`, `scenario.identity`, `scenario.os_install`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `cluster.name`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].network_adapters[].ip_address`, `nodes[].arc_machine_name`, `provisioning.simplified.site_name`, `provisioning.simplified.evidence_path`, `_metadata.schema_version`

Where in the code (file, function, keys read by name; 15 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `src/AzlSonar/Private/Infrastructure.ps1` | `ConvertFrom-AzlSonarInfrastructureTree` | 19 |
| `src/AzlSonar/Private/Details.ps1` | `Get-AzlSonarConfigKeyName` | 8 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `ConvertTo-AzlSonarExtensionNode` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `ConvertTo-AzlSonarOemNode` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `ConvertTo-AzlSonarSimplifiedNode` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Get-AzlSonarArcMachineStatus` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Get-AzlSonarDeploymentState` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Get-AzlSonarEdgeMachine` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Get-AzlSonarFailedStepText` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Get-AzlSonarInitialState` | 1 |
| `src/AzlSonar/Private/AzurePoller.ps1` | `Resolve-AzlSonarArcTarget` | 1 |
| `src/AzlSonar/Private/Config.ps1` | `ConvertTo-AzlSonarPublicConfig` | 1 |

### cicd-infra

**Reads (95):**
`devops.platform`, `devops.url`, `devops.organization`, `devops.project`, `devops.api_token`, `devops.subscription`, `devops.resource_group`, `devops.create_resource_group`, `devops.repository.name`, `devops.repository.template`, `devops.repository.visibility`, `devops.repository.default_branch`, `devops.settings.required_approvals`, `devops.settings.reviewers`, `devops.settings.squash_only`, `devops.settings.secret_scanning`, `devops.settings.resolve_conversations`, `devops.settings.required_status_checks`, `devops.environments[].name`, `devops.environments[].approval_required`, `devops.environments[].approvers`, `devops.environments[].wait_minutes`, `devops.environments[].deployment_branch`, `devops.pipelines.runner_label`, `devops.pipelines.environments.ztp`, `devops.pipelines.environments.os_configuration`, `devops.pipelines.environments.os_configuration_clear_storage`, `devops.pipelines.environments.arm_deployment`, `devops.pipelines.environments.cicd_infra`, `devops.pipelines.environments.terraform_deployment`, `devops.pipelines.environments.operations`, `devops.pipelines.schedules.check_for_updates`, `devops.pipelines.service_connection`, `devops.pipelines.variable_group`, `devops.pipelines.infrastructure_file`, `devops.pipelines.handoff_path`, `devops.pipelines.ansible_runner_label`, `devops.pipelines.ztp_runner_label`, `devops.pipelines.ztp_repository`, `devops.pipelines.ztp_ref`, `devops.pipelines.tool_versions.terraform`, `devops.pipelines.tool_versions.python`, `devops.pipelines.tool_versions.ansible_core`, `devops.pipelines.tool_versions.ansible_lint`, `devops.pipelines.tool_versions.az_powershell`, `devops.pipelines.tool_versions.powershell_yaml`, `devops.pipelines.tool_versions.az_keyvault`, `devops.authentication.method`, `devops.authentication.roles`, `devops.authentication.grant_graph_role_management`, `devops.authentication.register_encryption_at_host`, `devops.runners[].name`, `devops.runners[].os_type`, `devops.runners[].purpose`, `devops.runners[].count`, `devops.runners[].compute_type`, `devops.runners[].size`, `devops.runners[].labels`, `devops.runners[].registration_secret`, `devops.runners[].pool`, `devops.runners[].private_ips`, `devops.runners[].subnet.name`, `devops.runners[].subnet.prefix`, `devops.runners[].data_disk_gb`, `devops.runners[].admin_ssh_public_key`, `devops.runners[].admin_username`, `devops.runners[].nsg_name`, `devops.runners[].managed_identity_name`, `devops.runners[].windows_admin_password_secret`, `devops.runners[].zones`, `devops.runners[].os_disk_size_gb`, `devops.runners[].os_disk_type`, `devops.runners[].os_disk_caching`, `devops.runners[].data_disk_caching`, `devops.runners[].encryption_at_host`, `devops.runners[].image.publisher`, `devops.runners[].image.offer`, `devops.runners[].image.sku`, `devops.runners[].image.version`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `azure.resource_group`, `azure.automation_identity.name`, `azure.automation_identity.client_id`, `key_vaults[].name`, `key_vaults[].subscription_id`, `key_vaults[].resource_group`, `deployment.validate_timeout_minutes`, `deployment.deploy_timeout_minutes`, `landing_zone.subscriptions[].name`, `landing_zone.subscriptions[].id`, `landing_zone.subscriptions[].role`, `landing_zone.networks[].allow_forwarded_traffic`, `landing_zone.networks[].allow_gateway_transit`

Where in the code (file, function, keys read by name; 11 places):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `ConvertTo-AzlCicdSetting` | 76 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `(script)` | 31 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Get-AzlCicdPipelineInput` | 15 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `ConvertTo-AzlRunnerPool` | 14 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `ConvertTo-AzlRunnerTerraformVariable` | 4 |
| `scripts/deploy/01-cicd-infra/phase-01-cicd-setup/task-01-bootstrap/azurecli/New-CicdBootstrap.azcli.ps1` | `(script)` | 3 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Get-AzlCicdPipelineName` | 2 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Assert-AzlCicdNoClientSecret` | 1 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Export-AzlCicdPipelineSetting` | 1 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Set-AzlCicdVariable` | 1 |
| `scripts/common/cicd-infra/AzlCicdInfra.psm1` | `Set-AzlGitLabPipelineSchedule` | 1 |

### infrastructure-helpers

**Reads (52):**
`networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.ip_assignment`, `networking.management.site_ip_range.start`, `networking.management.site_ip_range.end`, `networking.management.provisioning_network`, `networking.management.static_method`, `networking.outbound.arc_gateway.name`, `networking.outbound.arc_gateway.resource_group`, `scenario.outbound_path`, `scenario.os_install`, `azure.subscription_id`, `azure.resource_group`, `cluster.name`, `cluster.witness.type`, `cluster.witness.storage_account`, `cluster.witness.path`, `deployment.events_directory`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].management.mac_address`, `nodes[].management.adapter_name`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].mac_address`, `nodes[].network_adapters[].slot`, `nodes[].network_adapters[].port_index`, `nodes[].network_adapters[].os_name_override`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].network_adapters[].ip_address`, `nodes[].network_adapters[].prefix_length`, `nodes[].network_adapters[].gateway`, `nodes[].network_adapters[].dns_servers`, `nodes[].network_adapters[].vlan_mode`, `nodes[].serial_number`, `nodes[].bmc.ip_address`, `nodes[].bmc.mac_address`, `nodes[].bmc.type`, `nodes[].arc_machine_name`, `nodes[].arc_resource_name`, `hardware.vendor`, `hardware.gpu.enabled`, `hardware.discovery.output_directory`, `provisioning.simplified.site_name`, `provisioning.simplified.evidence_path`, `landing_zone.storage_accounts[].name`, `landing_zone.storage_accounts[].resource_group`, `landing_zone.storage_accounts[].sku`, `_metadata.schema_version`, `_metadata.scope`

Where in the code (file, function, keys read by name; 19 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlManagementAdapter` | 13 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlClusterWitness` | 8 |
| `scripts/common/infrastructure/AzlInfrastructureEdit.psm1` | `Get-AzlDiscoveryChange` | 8 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlArcGateway` | 5 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlManagementNetwork` | 4 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlNodeNetworkAdapter` | 4 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Resolve-AzlDiscoveryDirectory` | 4 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlArcMachineName` | 3 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlInfrastructureNode` | 3 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlManagementMode` | 2 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AzlSiteIpRange` | 2 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Resolve-AzlEventsDirectory` | 2 |

### validator

**Reads (133):**
`identity.active_directory.domain_fqdn`, `identity.active_directory.ou_path`, `identity.active_directory.lcm_user.username`, `identity.active_directory.lcm_user.password`, `identity.active_directory.domain_join_account.username`, `identity.active_directory.domain_join_account.password`, `identity.active_directory.local_admin_members`, `identity.active_directory.domain_controllers`, `identity.local_admin.username`, `networking.management.subnet`, `networking.management.gateway`, `networking.management.vlan_id`, `networking.management.dns_servers`, `networking.management.ip_assignment`, `networking.management.use_dhcp`, `networking.management.provisioning_network`, `networking.management.static_method`, `networking.management.provisioning_dhcp_range.start`, `networking.management.provisioning_dhcp_range.end`, `networking.management.infrastructure_pool.start`, `networking.management.infrastructure_pool.end`, `networking.intents[].name`, `networking.intents[].traffic`, `networking.intents[].adapters`, `networking.storage.auto_ip`, `networking.storage.networks[].name`, `networking.storage.networks[].adapter`, `networking.storage.networks[].vlan_id`, `networking.storage.networks[].subnet`, `networking.logical_networks[].name`, `networking.logical_networks[].enabled`, `networking.logical_networks[].vm_switch_name`, `networking.logical_networks[].address_prefix`, `networking.outbound.proxy.url`, `networking.outbound.proxy.bypass`, `networking.outbound.arc_gateway.name`, `networking.outbound.private_path.firewall_private_ip`, `networking.outbound.private_path.firewall_port`, `networking.outbound.private_path.proxy_bypass`, `devops.platform`, `devops.resource_group`, `devops.environments[].name`, `devops.environments[].approval_required`, `devops.environments[].approvers`, `devops.authentication.method`, `devops.runners[].name`, `devops.runners[].os_type`, `devops.runners[].purpose`, `devops.runners[].count`, `devops.runners[].compute_type`, `devops.runners[].labels`, `devops.runners[].registration_secret`, `devops.runners[].subnet.prefix`, `devops.runners[].data_disk_gb`, `devops.runner_network.address_space`, `devops.runner_network.hub_peering.enabled`, `devops.runner_network.hub_peering.hub_network`, `devops.runner_network.hub_peering.hub_vnet_id`, `devops.runner_network.bmc_cidrs`, `scenario.identity`, `scenario.storage_architecture`, `scenario.storage_connectivity`, `scenario.topology`, `scenario.connectivity`, `scenario.cloud`, `scenario.outbound_path`, `scenario.os_install`, `azure.tenant_id`, `azure.location`, `azure.subscription_id`, `key_vaults[].name`, `key_vaults[].subscription_id`, `secrets.file.directory`, `secrets.command.executable`, `secrets.command.arguments`, `cluster.witness.type`, `cluster.key_vault.name`, `cluster.key_vault.create_new`, `deployment.validate_timeout_minutes`, `deployment.deploy_timeout_minutes`, `deployment.poll_seconds`, `deployment.poll_max_seconds`, `deployment.approval`, `deployment.acknowledge_known_issues`, `nodes[].name`, `nodes[].management.ip_address`, `nodes[].management.mac_address`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].roles`, `nodes[].network_adapters[].ip_assignment`, `nodes[].bmc.password`, `nodes[].zone`, `nodes[].storage_ips`, `nodes[].arc_machine_name`, `nodes[].arc_resource_name`, `hardware.bios_during_provisioning.*`, `hardware.sbe.publisher`, `hardware.sbe.family`, `hardware.sbe.version`, `hardware.sbe.bundle_path`, `hardware.sbe.requirement`, `hardware.sbe.not_applicable_reason`, `hardware.sbe.source_path`, `hardware.sbe.source_username`, `hardware.sbe.source_password`, `hardware.sbe.delivery`, `hardware.sbe.node_pull_url`, `storage.volumes[].name`, `storage.volumes[].resiliency`, `storage.san.type`, `storage.san.fibre_channel.fabrics[].name`, `storage.san.fibre_channel.target_wwpns[].wwpn`, `storage.san.fibre_channel.target_wwpns[].fabric`, `storage.san.iscsi.targets[].iqn`, `provisioning.os_version`, `provisioning.simplified.isolate_san_adapters`, `provisioning.simplified.ntp.configuration`, `provisioning.simplified.ntp.server`, `provisioning.simplified.ntp.alternate_server`, `provisioning.simplified.timeouts.bootstrap_minutes`, `provisioning.simplified.timeouts.bootstrap_voucher_minutes`, `os_configuration.clear_storage`, `landing_zone.subscriptions[].name`, `landing_zone.subscriptions[].id`, `landing_zone.subscriptions[].billing_scope`, `landing_zone.policy.required_tags`, `landing_zone.networks[].name`, `landing_zone.networks[].subscription`, `landing_zone.connectivity.bastion.network`, `landing_zone.virtual_machines[].name`, `landing_zone.virtual_machines[].subscription`, `landing_zone.virtual_machines[].network`, `_metadata.schema_version`

Where in the code (file, function, keys read by name; 15 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-SemanticFinding` | 43 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-ScriptInputFinding` | 24 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-CicdFinding` | 21 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-AdapterFinding` | 11 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-DomainJoinFinding` | 10 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-SanFinding` | 9 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-SbePresenceFinding` | 9 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-ZtpActionFinding` | 7 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-DeploymentOptionFinding` | 6 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-ProvisioningNetworkFinding` | 5 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-SbeDeliveryFinding` | 4 |
| `scripts/common/infrastructure/AzlInfrastructure.psm1` | `Get-OsConfigurationFinding` | 2 |

### toolkit-legacy-scripts

**Reads (300):** the keys are listed by section; the CSV has each key with the file and function.

- `azure`: 21 keys
- `cluster`: 6 keys
- `devops`: 2 keys
- `hardware`: 17 keys
- `identity`: 25 keys
- `key_vaults`: 1 keys
- `landing_zone`: 82 keys
- `network_devices`: 16 keys
- `networking`: 36 keys
- `nodes`: 6 keys
- `operations`: 21 keys
- `provisioning`: 4 keys
- `scenario`: 8 keys
- `sdn`: 5 keys
- `secrets`: 5 keys
- `security`: 11 keys
- `site`: 1 keys
- `storage`: 32 keys
- `tags`: 1 keys

Where in the code (file, function, keys read by name; 164 places, the first 12):

| File | Function | Keys |
| --- | --- | ---: |
| `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-11-deploy-management-vms/powershell/Deploy-ManagementVMs.ps1` | `(script)` | 22 |
| `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-06-network-security-groups/powershell/New-LandingZoneNsg.ps1` | `(script)` | 21 |
| `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/01-cicd-pipeline-deployment/phase-03-validation/task-01-verify-resources/azurecli/Test-ManagementResources.azcli.ps1` | `(script)` | 20 |
| `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-03-s2s-vpn-connection/powershell/New-VpnConnection.ps1` | `(script)` | 19 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-08-logical-network-creation/powershell/New-LogicalNetwork.ps1` | `(script)` | 19 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-07-configure-nsgs/azurecli/New-NetworkSecurityGroup.azcli.ps1` | `(script)` | 18 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-07-configure-nsgs/powershell/New-NetworkSecurityGroup.ps1` | `(script)` | 18 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-08-logical-network-creation/azurecli/New-LogicalNetwork.azcli.ps1` | `(script)` | 18 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-09-post-deployment-verification/powershell/Invoke-VerifyPostDeployment.ps1` | `(script)` | 17 |
| `scripts/deploy/05-operational-foundations/phase-01-sdn-deployment/task-02-configure-network-security-groups/azurecli/Set-NetworkSecurityGroupRule.azcli.ps1` | `(script)` | 17 |
| `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-11-deploy-management-vms/azurecli/Deploy-ManagementVMs.azcli.ps1` | `(script)` | 16 |
| `scripts/deploy/04-cluster-deployment/phase-06-post-deployment/task-05-storage-configuration/powershell/New-StorageVolume.ps1` | `(script)` | 16 |

## By ARM parameter: the template parameter and the file key it comes from

From `New-AzlArmParameterSet` (`scripts/common/arm-deployment/AzlArmDeployment.psm1`), which builds the parameters of Microsoft's quickstart template. **Direct**: keys the statement reads. **Through a helper**: keys read by a function the statement calls (for example `Get-AzlManagementAdapter`). **Also from**: values that are not in the file (the ZTP handoff, the OS configuration report, the SBE folder, a parameter of the command). **When**: the condition around the statement. Templates: how many of the seven quickstart templates declare the parameter (`config/azure/arm-templates/template-parameters.json`).

| ARM parameter | Direct (file keys) | Through a helper | Also from | When | Templates | Secret |
| --- | --- | --- | --- | --- | ---: | --- |
| `AzureStackLCMAdminPasssword` | not set by the builder (the template default applies) | | | | 1 | securestring |
| `AzureStackLCMAdminPassword` | `identity.active_directory.lcm_user.password` |  |  | `$identity -eq 'active_directory'` | 4 | securestring |
| `AzureStackLCMAdminUsername` | `identity.active_directory.lcm_user.username` |  |  | `$identity -eq 'active_directory'` | 5 |  |
| `adouPath` | `identity.active_directory.ou_path` |  |  | `$identity -eq 'active_directory'` | 5 |  |
| `arcNodeResourceIds` | `azure.resource_group`, `azure.subscription_id`, `nodes[].name` | `nodes[].arc_machine_name`, `nodes[].arc_resource_name` | ZTP handoff, parameter -ArcResourceId |  | 6 |  |
| `bitlockerBootVolume` | `security.bitlocker_boot_volume` |  |  |  | 7 |  |
| `bitlockerDataVolumes` | `security.bitlocker_data_volumes` |  |  |  | 7 |  |
| `chapCredential` | `storage.san.iscsi.chap.secret` |  |  | `$chapOn` | 1 | securestring |
| `chapType` | `storage.san.iscsi.chap.enabled`, `storage.san.iscsi.chap.mutual` |  |  | `$template.Name -eq 'create-cluster-san-iscsi'` | 1 |  |
| `chapUsername` | `storage.san.iscsi.chap.username` |  |  | `$chapOn` | 1 |  |
| `clusterName` | `cluster.name` |  |  |  | 7 |  |
| `clusterPattern` |  |  |  | `$template.Name -eq 'create-cluster-rac-enabled'` | 1 |  |
| `clusterWitnessStorageAccountName` | `cluster.witness.storage_account`, `cluster.witness.type` |  |  |  | 7 |  |
| `configurationMode` | `storage.configuration_mode` |  |  |  | 7 |  |
| `createNewKeyVault` | `cluster.key_vault.create_new` |  |  |  | 7 |  |
| `credentialGuardEnforced` | `security.credential_guard` |  |  |  | 7 |  |
| `customLocation` | `azure.custom_location`, `cluster.name` |  |  |  | 7 |  |
| `defaultGateway` | `networking.management.gateway` |  |  |  | 7 |  |
| `deploymentMode` | `cluster.deployment_mode` |  | parameter -Mode |  | 7 |  |
| `diagnosticStorageAccountName` | `cluster.diagnostics.storage_account` |  |  |  | 7 |  |
| `dnsServerConfig` | `identity.local_identity.dns_server_config` |  |  | `else of: $identity -eq 'active_directory'` | 2 |  |
| `dnsServers` | `networking.management.dns_servers` |  |  |  | 7 |  |
| `dnsZones` | `identity.local_identity.dns_forwarders`, `identity.local_identity.dns_zone` |  |  | `else of: $identity -eq 'active_directory'` | 2 |  |
| `domainFqdn` | `identity.active_directory.domain_fqdn` |  |  | `$identity -eq 'active_directory'` | 5 |  |
| `driftControlEnforced` | `security.drift_control` |  |  |  | 7 |  |
| `enableStorageAutoIp` | `networking.storage.auto_ip` |  |  | `else of: $template.Name -in 'create-cluster-san', 'create-cluster-adless-san', 'create-cluster-san-iscsi'` | 4 |  |
| `endingIPAddress` | `networking.management.infrastructure_pool.end` |  |  |  | 7 |  |
| `episodicDataUpload` | `security.telemetry.episodic_data_upload` |  |  |  | 7 |  |
| `euLocation` | `security.telemetry.eu_location` |  |  |  | 7 |  |
| `hciResourceProviderObjectID` | `azure.hci_resource_provider_object_id` |  | parameter -HciResourceProviderObjectId |  | 7 |  |
| `identityProvider` |  |  |  | `else of: $identity -eq 'active_directory'` | 2 |  |
| `infraPerfLunId` | `storage.san.performance_history_lun_id` |  | OS configuration report, parameter -SanLunIdSource | `$template.Name -in 'create-cluster-san', 'create-cluster-adless-san', 'create-cluster-san-iscsi'` | 3 |  |
| `infraVolLunId` | `storage.san.infra_volume_lun_id` |  | OS configuration report, parameter -SanLunIdSource | `$template.Name -in 'create-cluster-san', 'create-cluster-adless-san', 'create-cluster-san-iscsi'` | 3 |  |
| `intentList` | `networking.intents` | `nodes[].name`, `nodes[].network_adapters[].name` | OS configuration report, ZTP handoff |  | 7 |  |
| `keyVaultName` | `cluster.key_vault.name` |  |  |  | 7 |  |
| `localAdminPassword` | `identity.local_admin.password` |  |  |  | 7 | securestring |
| `localAdminUserName` | `identity.local_admin.username` |  |  |  | 7 |  |
| `localAvailabilityZones` |  |  |  | `$template.Name -eq 'create-cluster-rac-enabled'` | 1 |  |
| `location` | `azure.location` |  |  |  | 7 |  |
| `logsRetentionInDays` | `cluster.diagnostics.logs_retention_days` |  |  |  | 7 |  |
| `namingPrefix` | `cluster.naming_prefix` |  |  |  | 7 |  |
| `networkingPattern` | `networking.intents` |  |  |  | 6 |  |
| `networkingType` | `scenario.storage_connectivity` |  |  |  | 6 |  |
| `nodes` | `azure.resource_group`, `azure.subscription_id`, `networking.storage.networks[].adapter`, `networking.storage.networks[].name`, `networking.storage.networks[].vlan_id`, `nodes[].name`, `nodes[].network_adapters[].name`, `nodes[].network_adapters[].roles`, `nodes[].san.initiator_iqn`, `storage.san.iscsi.jumbo_packet`, `storage.san.iscsi.networks[].next_hop`, `storage.san.iscsi.networks[].subnet`, `storage.san.iscsi.networks[].vlan_id`, `storage.san.iscsi.targets[].fabric`, `storage.san.iscsi.targets[].portals` | `networking.management`, `networking.management.dns_servers`, `networking.management.gateway`, `networking.management.ip_assignment`, `networking.management.subnet`, `networking.management.vlan_id`, ... (21) | OS configuration report, ZTP handoff, parameter -ArcResourceId | `$template.Name -eq 'create-cluster-san-iscsi'` | 1 |  |
| `partnerCredentiallist` |  |  |  | `$sbeConfigured` | 7 |  |
| `partnerProperties` |  |  |  | `$sbeConfigured` | 7 |  |
| `physicalNodesSettings` | `nodes[].name` | `networking.management`, `networking.management.dns_servers`, `networking.management.gateway`, `networking.management.subnet`, `networking.management.vlan_id`, `nodes[].network_adapters[].dns_servers`, ... (14) |  |  | 6 |  |
| `sanNetworkList` | `networking.cluster_network_properties.bandwidth_percentage_smb`, `networking.cluster_network_properties.jumbo_packet`, `networking.cluster_network_properties.priority_cluster`, `networking.cluster_network_properties.priority_smb`, `networking.cluster_networks[].adapter`, `networking.cluster_networks[].name`, `networking.cluster_networks[].subnet`, `networking.cluster_networks[].vlan_id` | `nodes[].name`, `nodes[].network_adapters[].name` | OS configuration report, ZTP handoff | `$template.Name -in 'create-cluster-san', 'create-cluster-adless-san', 'create-cluster-san-iscsi'` | 3 |  |
| `sbeFamily` | `hardware.sbe.family` |  | SBE folder (Get-AzlSbeBundle) |  | 7 |  |
| `sbeManifestCreationDate` | `hardware.sbe.manifest_creation_date` |  | SBE folder (Get-AzlSbeBundle) |  | 7 |  |
| `sbeManifestSource` | `hardware.sbe.manifest_source` |  | SBE folder (Get-AzlSbeBundle) |  | 7 |  |
| `sbePublisher` | `hardware.sbe.publisher` |  | SBE folder (Get-AzlSbeBundle) |  | 7 |  |
| `sbeVersion` | `hardware.sbe.version` |  | SBE folder (Get-AzlSbeBundle) |  | 7 |  |
| `securityLevel` | `security.level` |  |  |  | 6 |  |
| `smbClusterEncryption` | `security.smb_cluster_encryption` |  |  |  | 7 |  |
| `smbSigningEnforced` | `security.smb_signing` |  |  |  | 7 |  |
| `softDeleteRetentionDays` | `cluster.key_vault.soft_delete_retention_days` |  |  |  | 7 |  |
| `startingIPAddress` | `networking.management.infrastructure_pool.start` |  |  |  | 7 |  |
| `storageAccountType` | `cluster.diagnostics.storage_account_type` |  |  |  | 7 |  |
| `storageConnectivitySwitchless` | `scenario.storage_connectivity` |  |  |  | 7 |  |
| `storageNetworkList` | `networking.storage.auto_ip`, `networking.storage.networks[].adapter`, `networking.storage.networks[].name`, `networking.storage.networks[].subnet`, `networking.storage.networks[].vlan_id`, `nodes[].name`, `nodes[].storage_ips`, `storage.san.iscsi.networks[].subnet`, `storage.san.iscsi.networks[].vlan_id` | `nodes[].network_adapters[].name` | OS configuration report | `else of: $template.Name -in 'create-cluster-san', 'create-cluster-adless-san', 'create-cluster-san-iscsi'` | 4 |  |
| `streamingDataClient` | `security.telemetry.streaming_data` |  |  |  | 7 |  |
| `subnetMask` | `networking.management.subnet` |  |  |  | 7 |  |
| `tenantId` | `azure.tenant_id` |  |  |  | 7 |  |
| `useDhcp` | `networking.management.use_dhcp` |  |  |  | 7 |  |
| `wdacEnforced` | `security.wdac` |  |  |  | 7 |  |
| `witnessType` | `cluster.witness.type` |  |  |  | 7 |  |

## Where do I set X: the 40 most used variables

Ranked by how many different tools read the key, then how many places in the code. All of these are keys of `infrastructure.yml`: you set them in the file (or answer the Trailwright question that writes it), then run the phase that reads them.

| Variable | What it is | Set it by | Read by | Becomes |
| --- | --- | --- | --- | --- |
| `azure.subscription_id` | Subscription ID (GUID) of the Arc machines and the cluster, and of the site and edge machines unless provisioning.simplified.subscription_id names another one. | operator by hand; Trailwright questionnaire | arm-deployment; cicd-infra; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; OS ArcRegistration; Sonar subscriptionId |
| `azure.resource_group` | Resource group of the Arc machines and the cluster: 1 to 90 characters (letters, digits, hyphen, underscore, period, parentheses). | operator by hand; Trailwright questionnaire | arm-deployment; cicd-infra; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; OS ArcRegistration; Sonar resourceGroup |
| `nodes[].name` | Host name: up to 15 characters. | operator by hand; Trailwright questionnaire; Dell/Redfish discovery (proposed) | arm-deployment; discovery; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; physicalNodesSettings; storageNetworkList; OS Hostname; Network; RemoteManagement; Sonar nodes[].name; Gate ND-001; NW-001; NW-015; SB-005; ST-011 |
| `nodes[].network_adapters[].roles` | What the port is for: management, compute, storage (the Network ATC traffic types), provisioning (the maintenance environment of simplified provisioning reache... | operator by hand; Dell/Redfish discovery (proposed) | arm-deployment; discovery; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM nodes; OS Dns; Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 |
| `azure.tenant_id` | Microsoft Entra tenant ID (GUID) of the subscription. | operator by hand; Trailwright questionnaire | arm-deployment; cicd-infra; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM tenantId; OS ArcRegistration |
| `azure.location` | Azure region, for example eastus. | operator by hand; Trailwright questionnaire | arm-deployment; cicd-infra; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM location; OS ArcRegistration; Gate NW-005 |
| `cluster.name` | Cluster name: a NetBIOS name of up to 15 characters. | operator by hand; Trailwright questionnaire | arm-deployment; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | ARM clusterName; customLocation; OS RemoteManagement; Sonar clusterName |
| `scenario.identity` | active_directory: machines join an AD domain (needs identity.active_directory). local_identity: no AD, secrets in Key Vault (needs identity.local_identity). ht... | operator by hand; Trailwright questionnaire | arm-deployment; discovery; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | OS DomainJoin; Sonar identityModel; Gate RD-006 |
| `scenario.os_install` | iso: the OS is installed from an ISO (by hand or out-of-band). simplified: simplified machine provisioning from Azure, which azurelocal-ztp automates (needs pr... | operator by hand; Trailwright questionnaire | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | Sonar provisioningRoute |
| `networking.management.subnet` | CIDR. | operator by hand; Trailwright questionnaire | arm-deployment; infrastructure-helpers; os-configuration; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM subnetMask; OS Dns; Network; NicNames; RemoteManagement; UnusedAdapters; Gate NW-015 |
| `nodes[].management.ip_address` | Management address. | operator by hand; Trailwright questionnaire | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | OS Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 |
| `nodes[].network_adapters[].ip_address` | The host address. | operator by hand | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | OS Dns; Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 |
| `hardware.vendor` | OEM, for example Dell, HPE, Lenovo or DataON. azurelocal-ztp picks config/oem/<vendor>.json from it (the BMC log services and signals of its Bootstrap watch, t... | operator by hand; Trailwright questionnaire | arm-deployment; discovery; infrastructure-helpers; os-configuration; toolkit-legacy-scripts; ztp | OS Drivers; Sbe |
| `identity.local_admin.username` | User name of the deployment local administrator on every machine (ARM localAdminUserName). | operator by hand; Trailwright questionnaire | arm-deployment; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | ARM localAdminUserName; OS LocalAdmin |
| `identity.active_directory.domain_fqdn` | ARM domainFqdn. | operator by hand; Trailwright questionnaire | arm-deployment; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM domainFqdn; OS DomainJoin; RemoteManagement |
| `networking.management.dns_servers` | ARM dnsServers. | operator by hand; Trailwright questionnaire | arm-deployment; infrastructure-helpers; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM dnsServers; OS Dns; Network; NicNames; UnusedAdapters; Gate ND-006; NW-015 |
| `identity.active_directory.ou_path` | Distinguished name of the dedicated OU. | operator by hand; Trailwright questionnaire | arm-deployment; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM adouPath; OS DomainJoin |
| `_metadata.schema_version` | The schema version this file follows. | operator by hand | arm-deployment; infrastructure-helpers; os-configuration; sonar; ztp |  |
| `key_vaults[].name` | Key Vault name, as a keyvault://<name>/<secret> reference uses it: 3 to 24 characters, letters, digits and hyphens. | operator by hand | arm-deployment; cicd-infra; pre-cluster-verification; toolkit-legacy-scripts; ztp |  |
| `scenario.storage_architecture` | s2d: Storage Spaces Direct (hyperconverged). san: external SAN only (disaggregated; needs storage.san). hybrid: both (S2D plus a SAN). san and hybrid TELL THE... | operator by hand; Trailwright questionnaire; default | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS ClearStorage; Mpio; SanVerify; Gate NW-013; ST-004; ST-008 |
| `identity.active_directory.lcm_user.username` | Name only, no domain. | operator by hand; Trailwright questionnaire | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM AzureStackLCMAdminUsername; OS DomainJoin; RemoteManagement |
| `identity.local_admin.password` | At least 14 characters with lowercase, uppercase, a digit and a special character. | operator by hand; Trailwright questionnaire; Key Vault reference (keyvault://) | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM localAdminPassword; OS LocalAdmin |
| `identity.active_directory.lcm_user.password` | At least 14 characters with lowercase, uppercase, a digit and a special character. | operator by hand; Trailwright questionnaire; Key Vault reference (keyvault://) | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM AzureStackLCMAdminPassword; OS RemoteManagement; ~DomainJoin |
| `identity.active_directory.netbios_name` | Up to 15 letters, digits and hyphens. | operator by hand; Trailwright questionnaire | os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | OS DomainJoin; RemoteManagement |
| `nodes[].bmc.ip_address` | IPv4 address of the BMC (iDRAC, iLO, XCC). | operator by hand; Trailwright questionnaire | discovery; infrastructure-helpers; toolkit-legacy-scripts; ztp |  |
| `networking.management.gateway` | The one default gateway. | operator by hand; Trailwright questionnaire | arm-deployment; infrastructure-helpers; pre-cluster-verification; ztp | ARM defaultGateway; OS Dns; Network; NicNames; UnusedAdapters; Gate NW-004; NW-015 |
| `nodes[].network_adapters[].ip_assignment` | How the installed OS gets this port's host address before deployment. | operator by hand; Dell/Redfish discovery (proposed) | infrastructure-helpers; os-configuration; sonar; ztp | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement |
| `nodes[].network_adapters[].name` | The port's name in this file: the key that networking.intents[].adapters, networking.storage.networks[].adapter and networking.cluster_networks[].adapter use. | operator by hand; Dell/Redfish discovery (proposed) | arm-deployment; infrastructure-helpers; os-configuration; ztp | ARM nodes; OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-001 (named) |
| `scenario.outbound_path` | How the machines reach Azure. | operator by hand; Trailwright questionnaire | infrastructure-helpers; os-configuration; pre-cluster-verification; ztp | OS ArcRegistration; Gate NW-006 |
| `storage.san.type` | Whether the SAN is fibre_channel or iscsi. | operator by hand; Trailwright questionnaire | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS Mpio; SanVerify; Gate ST-011 |
| `networking.management.vlan_id` | 0 means untagged. | operator by hand; Trailwright questionnaire | infrastructure-helpers; pre-cluster-verification; toolkit-legacy-scripts; ztp | OS Dns; Network; NicNames; UnusedAdapters; Gate NW-013; NW-015 |
| `scenario.cloud` | Azure public cloud or Azure Government. | operator by hand; Trailwright questionnaire | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS ArcRegistration; Gate NW-005 |
| `nodes[].arc_machine_name` | Name of the machine's Arc resource (Microsoft.HybridCompute/machines). | operator by hand; Trailwright questionnaire | infrastructure-helpers; sonar; toolkit-legacy-scripts; ztp | OS Network |
| `hardware.model` | Model, for example AX-760. | operator by hand; Trailwright questionnaire | discovery; pre-cluster-verification; toolkit-legacy-scripts; ztp | Gate SB-001; SB-002; SB-003; SB-004; SB-005; SB-006; SB-007 |
| `identity.active_directory.domain_controllers` | Addresses of domain controllers, for pre-checks and for the domain join. | operator by hand; Trailwright questionnaire | discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS DomainJoin; Gate NW-015 |
| `nodes[].network_adapters[].mac_address` | The port's identity. | operator by hand; Dell/Redfish discovery (proposed) | discovery; infrastructure-helpers; os-configuration; ztp | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-013 (named) |
| `networking.management.infrastructure_pool.start` | First address of the pool the Azure Local infrastructure services use (ARM startingIPAddress): inside the management subnet, outside every machine address and... | operator by hand; Trailwright questionnaire | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM startingIPAddress; OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters; Gate NW-015 |
| `azure.hci_resource_provider_object_id` | Object ID of the Azure Local resource provider's service principal (application 1412d89f-b8a8-4111-b4fd-e82905cbd85d) in the tenant. | operator by hand; Trailwright questionnaire | arm-deployment; pre-cluster-verification; ztp | ARM hciResourceProviderObjectID |
| `scenario.connectivity` | connected to Azure, or disconnected operations (needs the disconnected section). | operator by hand; Trailwright questionnaire | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | Gate NW-005 |
| `hardware.sbe.bundle_path` | Folder on the management host with the OEM's SBE files as downloaded: one SBE_*.zip, its SBE_*.xml and SBE_Discovery_<oem>.xml. | operator by hand; Trailwright questionnaire | arm-deployment; os-configuration; toolkit-legacy-scripts | OS Drivers; Sbe |

## Unread and placeholder variables

Variables the registry documents that no tool in the scan reads by name. Each is either a key a coming phase will read, a key only the validator checks, or a name kept for compatibility. Nothing here is an error; it is the list to look at before you spend time filling a key in that nothing uses yet.

### Placeholder: documented, not read by any tool in the scan (190)

| Variable | Tools | Provided by | Note |
| --- | --- | --- | --- |
| `site.location` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `site.datacenter` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `site.owner` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `environment.name` | trailwright; ranger | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `environment.type` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `environment.owner` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `environment.description` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `identity.active_directory.forest_functional_level` | ansible | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `identity.active_directory.domain_functional_level` | ansible | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `identity.active_directory.dns_forwarders` | ansible | operator by hand | documented in the registry; no tool in the scan reads it |
| `networking.oob.gateway` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.oob.vlan_id` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `networking.storage.switchless_links` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.storage.tor_switches` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.storage.layout` | os_configuration; trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.outbound.private_path.transport` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.outbound.private_path.virtual_network` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `networking.outbound.private_path.workload_subnet` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `networking.outbound.private_path.firewall_subnet` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `networking.outbound.private_path.arc_private_link_scope` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `security.defender_for_cloud.alert_notifications` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `security.defender_for_cloud.alerts_to_admins` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `operations.update_method` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.backup.enabled` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.backup.approach` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.backup.solution` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.backup.recovery_vault` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.backup.resource_group` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.backup.policy` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.method` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.recovery_vault` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.resource_group` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.replication_policy` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.recovery_plan` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.network` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.test_network` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.storage_account` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.target_rto_minutes` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.disaster_recovery.target_rpo_minutes` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `operations.licensing.azure_verification_for_vms` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runners[].identity_client_id` | cicd_infra; ansible | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.vnet_name` | cicd_infra; terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.dns_servers` | cicd_infra; terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.reachable_cidrs` | cicd_infra; terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.reachable_tcp_ports` | cicd_infra; terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.admin_source_cidrs` | cicd_infra; terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.allow_internet_https` | cicd_infra; terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.allow_internet_http` | cicd_infra; terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `devops.runner_network.allow_icmp` | cicd_infra; terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `devops.runner.name` | cicd_infra; trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `devops.runner.type` | cicd_infra; trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `devops.runner.subscription` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.resource_group` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.network` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.subnet` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.private_ip` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.size` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.labels` | cicd_infra | operator by hand | documented in the registry; no tool in the scan reads it |
| `devops.runner.registration_token` | cicd_infra | operator by hand; Key Vault reference (keyvault://) | documented in the registry; no tool in the scan reads it |
| `scenario.deploy_method` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `azure.automation_identity.resource_group_roles[].resource_group` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.automation_identity.resource_group_roles[].roles` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.arc_registration_identity.name` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.role_sets.deployment` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.role_sets.deployment_subscription` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.role_sets.arc_registration` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.role_sets.arb_deployment` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `azure.role_sets.hci_resource_provider` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `key_vaults[].purpose` | cicd_infra; trailwright; loadtools | operator by hand | documented in the registry; no tool in the scan reads it |
| `key_vaults[].soft_delete_retention_days` | deployment; terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `key_vaults[].allowed_ip_ranges` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.name` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.resource_group` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.size` |  | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `management_vm.image_sku` |  | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `management_vm.os_disk_type` |  | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `management_vm.admin_username` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.admin_password` |  | operator by hand; Key Vault reference (keyvault://) | documented in the registry; no tool in the scan reads it |
| `management_vm.subnet_id` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.toolkit_repository` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.toolkit_path` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `management_vm.wsl_distribution` |  | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.resume` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.require_os_configuration_report` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.skip_preconditions` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `deployment.deployment_settings_api_version` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `deployment.sbe_catalog_path` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `deployment.pre_cluster_verification_max_age_hours` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.verification_min_memory_gib` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.verification_min_boot_disk_gb` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.verification_min_data_disk_gb` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.verification_min_link_gbps` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.verification_max_clock_skew_seconds` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `deployment.pre_cluster_verification_report_directory` | deployment; monitoring | operator by hand | documented in the registry; no tool in the scan reads it |
| `deployment.register_resource_providers` | deployment | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].vendor` | os_configuration; discovery | operator by hand; Dell/Redfish discovery (proposed) | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].speed_gbps` | os_configuration | operator by hand; Dell/Redfish discovery (proposed) | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].allowed_vlans` | deployment | operator by hand | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].switch_port.switch` | os_configuration | operator by hand | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].switch_port.port` | os_configuration | operator by hand | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].switch_port.description` | os_configuration | operator by hand | documented in the registry; no tool in the scan reads it |
| `nodes[].network_adapters[].notes` | os_configuration | operator by hand | documented in the registry; no tool in the scan reads it |
| `nodes[].rack` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].label` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].make` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].model` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].ports[].name` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].ports[].speed_gbps` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].ports[].rdma` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.network_cards[].ports[].role` | os_configuration; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.boot_drives.type` | discovery | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.boot_drives.count` | discovery | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.boot_drives.size_gb` | discovery | operator by hand | documented in the registry; no tool in the scan reads it |
| `hardware.boot_drives.model` | discovery | operator by hand | documented in the registry; no tool in the scan reads it |
| `storage.san.array.name` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `storage.san.array.management_address` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `storage.san.fibre_channel.fabrics[].switch` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `storage.san.fibre_channel.fabrics[].zone_set` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `provisioning.iso.image_source` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `os_configuration.remoting.transport` | os_configuration; ansible | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `disconnected.role` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.base_path` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.domain_suffix` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.ingress.ip_address` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.ingress.gateway` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.ingress.prefix_length` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.management.ip_address` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.management.gateway` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.management.prefix_length` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.dns_server` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.time_servers` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.authority` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.client_id` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.root_operator_upn` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.ldap_server` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.ldaps` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.identity.sync_group_identifier` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.operator_subscription_name` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.resource_group` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `disconnected.internal_ca` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `network_devices[].model` | trailwright; draftsman | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].serial_number` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].firmware_version` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].management.vlan_id` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].ha.enabled` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].ha.mode` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `network_devices[].ports.uplinks` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.management_groups[].role` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.subscriptions[].workload` |  | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].policy_definition_id` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].display_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].description` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].enforce` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.assignments[].non_compliance_message` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].resource_group` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].policy_definition_id` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].display_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].description` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].enforce` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.policy.resource_group_assignments[].non_compliance_message` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.networks[].role` | cicd_infra; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.networks[].address_space` | cicd_infra; terraform; trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.networks[].dns_servers` | cicd_infra; terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.networks[].peer_with` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.networks[].use_remote_gateways` | cicd_infra | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.vpn_gateway.public_ip_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.vpn_gateway.secondary_public_ip_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.vpn_gateway.active_active` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.bastion.public_ip_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.nat_gateway.public_ip_name` | terraform | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.nat_gateway.sku` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.firewall.name` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.firewall.resource_group` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.firewall.sku` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.connectivity.firewall.private_ip` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].dc_promotion` | ansible | operator by hand | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].dsrm_password` | ansible | operator by hand; Key Vault reference (keyvault://) | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].os_disk_size_gb` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].os_disk_type` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].os_disk_caching` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.virtual_machines[].image_version` | terraform | operator by hand; default | documented in the registry; no tool in the scan reads it |
| `landing_zone.log_analytics.name` | trailwright | operator by hand; Trailwright questionnaire | documented in the registry; no tool in the scan reads it |
| `landing_zone.storage_accounts[].purpose` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `extensions` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `_metadata.file_version` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `_metadata.last_updated` |  | operator by hand | documented in the registry; no tool in the scan reads it |
| `_metadata.generated_by` | trailwright | operator by hand | documented in the registry; no tool in the scan reads it |
| `_metadata.notes` |  | operator by hand | documented in the registry; no tool in the scan reads it |

### Validated only: the validator names it, nothing consumes it (10)

| Variable | Tools | Provided by | Note |
| --- | --- | --- | --- |
| `devops.runner_network.address_space` | cicd_infra; terraform | operator by hand | only the validator names it |
| `devops.runner_network.bmc_cidrs` | cicd_infra; terraform | operator by hand | only the validator names it |
| `deployment.poll_seconds` | deployment | operator by hand; default | only the validator names it |
| `deployment.poll_max_seconds` | deployment | operator by hand; default | only the validator names it |
| `deployment.approval` | deployment | operator by hand; default | only the validator names it |
| `deployment.acknowledge_known_issues` | deployment | operator by hand | only the validator names it |
| `storage.san.fibre_channel.fabrics[].name` | deployment | operator by hand | only the validator names it |
| `storage.san.fibre_channel.target_wwpns[].wwpn` | deployment | operator by hand | only the validator names it |
| `storage.san.fibre_channel.target_wwpns[].fabric` | deployment | operator by hand | only the validator names it |
| `landing_zone.subscriptions[].billing_scope` |  | operator by hand | only the validator names it |

### Read as part: no tool names the key; a tool reads the section or list that holds it (77)

| Variable | Tools | Provided by | Note |
| --- | --- | --- | --- |
| `identity.entra.pim.eligible_assignments[].group` | deployment | operator by hand | read as part by toolkit-legacy-scripts |
| `identity.entra.pim.eligible_assignments[].role` | deployment | operator by hand | read as part by toolkit-legacy-scripts |
| `identity.entra.pim.eligible_assignments[].max_activation_hours` | deployment | operator by hand; default | read as part by toolkit-legacy-scripts |
| `identity.entra.pim.eligible_assignments[].require_justification` | deployment | operator by hand; default | read as part by toolkit-legacy-scripts |
| `identity.entra.pim.eligible_assignments[].require_approval` | deployment | operator by hand; default | read as part by toolkit-legacy-scripts |
| `identity.entra.conditional_access.policies[].name` | deployment | operator by hand | read as part by toolkit-legacy-scripts |
| `identity.entra.conditional_access.policies[].state` | deployment | operator by hand; default | read as part by toolkit-legacy-scripts |
| `identity.entra.conditional_access.policies[].include_groups` | deployment | operator by hand | read as part by toolkit-legacy-scripts |
| `identity.entra.conditional_access.policies[].exclude_groups` | deployment | operator by hand | read as part by toolkit-legacy-scripts |
| `identity.entra.conditional_access.policies[].require_mfa` | deployment | operator by hand; default | read as part by toolkit-legacy-scripts |
| `networking.management.provisioning_dhcp_range.start` | ztp; os_configuration; trailwright | operator by hand | read as part by ztp |
| `networking.management.provisioning_dhcp_range.end` | ztp; os_configuration; trailwright | operator by hand | read as part by ztp |
| `networking.intents[].overrides.qos.cluster_priority` | os_configuration; deployment; trailwright | operator by hand; default | read as part by arm-deployment |
| `networking.intents[].overrides.qos.smb_priority` | os_configuration; deployment; trailwright | operator by hand; default | read as part by arm-deployment |
| `networking.intents[].overrides.qos.smb_bandwidth_percent` | os_configuration; deployment; trailwright | operator by hand; default | read as part by arm-deployment |
| `networking.intents[].overrides.adapter.network_direct_technology` | os_configuration; deployment; trailwright | operator by hand; default | read as part by arm-deployment |
| `networking.intents[].overrides.virtual_switch.enable_iov` | os_configuration; deployment; trailwright | operator by hand | read as part by arm-deployment |
| `networking.intents[].overrides.virtual_switch.load_balancing_algorithm` | os_configuration; deployment; trailwright | operator by hand | read as part by arm-deployment |
| `networking.cluster_networks[].purpose` | os_configuration | operator by hand | read as part by os-configuration; pre-cluster-verification |
| `devops.runner_network.hub_peering.enabled` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.runner_network.hub_peering.hub_network` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_network.hub_peering.hub_vnet_id` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_network.hub_peering.use_remote_gateways` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.runner_network.hub_peering.create_hub_side` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.runner_network.hub_peering.spoke_name` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_network.hub_peering.hub_name` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.resource_groups` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.rbac_administrator` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.runner_access.rbac_delegable_role_ids` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.arc_run_command` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.runner_access.key_vaults` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.additional_role_assignments[].name` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.additional_role_assignments[].scope` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.runner_access.additional_role_assignments[].role_definition_name` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.state.subscription_id` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.state.key` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.storage_account` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.state.container` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.resource_group` | cicd_infra; terraform | operator by hand | read as part by cicd-infra |
| `devops.state.azure_local_key` | cicd_infra; terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.replication_type` | terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.public_network_access` | terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.allowed_ip_ranges` | terraform | operator by hand | read as part by cicd-infra |
| `devops.state.versioning` | terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.blob_soft_delete_days` | terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.container_soft_delete_days` | terraform | operator by hand; default | read as part by cicd-infra |
| `devops.state.network_bypass` | terraform | operator by hand; default | read as part by cicd-infra |
| `nodes[].bios_during_provisioning.*` | ztp; os_configuration | operator by hand | read as part by infrastructure-helpers; ztp |
| `nodes[].san.hbas[].ports[].fabric` | deployment | operator by hand | read as part by pre-cluster-verification |
| `hardware.bios_during_provisioning.*` | ztp | operator by hand | read as part by infrastructure-helpers; ztp |
| `hardware.sbe.manifest_source` | deployment; trailwright | operator by hand | read as part by ztp |
| `hardware.sbe.manifest_creation_date` | deployment; trailwright | operator by hand | read as part by ztp |
| `hardware.sbe.allow_unvalidated` | trailwright | operator by hand; Trailwright questionnaire | read as part by ztp |
| `hardware.drives.capacity.size_tb` | discovery; trailwright; surveyor | operator by hand | read as part by discovery; infrastructure-helpers |
| `hardware.drives.capacity.model` | discovery; trailwright | operator by hand | read as part by discovery; infrastructure-helpers |
| `hardware.drives.cache.media` | discovery; trailwright; surveyor | operator by hand | read as part by discovery; infrastructure-helpers |
| `hardware.drives.cache.count` | discovery; trailwright; surveyor | operator by hand | read as part by discovery; infrastructure-helpers |
| `hardware.drives.cache.size_tb` | discovery; trailwright; surveyor | operator by hand | read as part by discovery; infrastructure-helpers |
| `hardware.drives.cache.model` | discovery; trailwright | operator by hand | read as part by discovery; infrastructure-helpers |
| `provisioning.simplified.ntp.configuration` | ztp; trailwright | operator by hand; default | read as part by ztp |
| `provisioning.simplified.ntp.server` | ztp; trailwright | operator by hand | read as part by ztp |
| `provisioning.simplified.ntp.alternate_server` | ztp | operator by hand | read as part by ztp |
| `provisioning.simplified.usb_image.size_gb` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.usb_image.name_prefix` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.maintenance_environment.port` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.maintenance_environment.username` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.bootstrap_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.bootstrap_voucher_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.bootstrap_stall_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.voucher_wait_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.device_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.ready_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.network_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.restore_settle_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.bios_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.adapters_minutes` | ztp | operator by hand; default | read as part by ztp |
| `provisioning.simplified.timeouts.poll_interval_seconds` | ztp | operator by hand; default | read as part by ztp |

### Deprecated, with what replaces them (12)

| Variable | Replaced by | Still read by |
| --- | --- | --- |
| `networking.onprem.network_intents[].jumbo_packet_size` | `networking.intents[].overrides.adapter.jumbo_packet` |  |
| `networking.onprem.network_intents[].network_direct_enabled` | `networking.intents[].overrides.adapter.network_direct` |  |
| `networking.onprem.network_intents[].network_direct_technology` | `networking.intents[].overrides.adapter.network_direct_technology` |  |
| `networking.onprem.network_devices.jumbo_frames_mtu` | `networking.intents[].overrides.adapter.jumbo_packet` |  |
| `networking.management.ip_assignment` | (none named) | infrastructure-helpers; ztp |
| `compute.clusters.azure_local.azl_storage_rdma_technology` | `networking.intents[].overrides.adapter.network_direct_technology` |  |
| `compute.clusters.azure_local.vm_switch_name` | `networking.logical_networks[].vm_switch_name` |  |
| `security.defender.def_alert_notifications` | `security.defender_for_cloud.alert_notifications` |  |
| `security.defender.def_alerts_to_admins` | `security.defender_for_cloud.alerts_to_admins` |  |
| `devops.terraform.tf_backend_storage_account` | (none named) |  |
| `devops.terraform.tf_backend_container` | (none named) |  |
| `nodes[].arc_resource_name` | (none named) | infrastructure-helpers; ztp |

### Tool variables the tool documents and does not read yet (203)

| Variable | Owner | Kind |
| --- | --- | --- |
| `tools.loadtools.config_keys.config_variables_variables_yml.collect_volume_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.base_vhd_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.vm_count_per_node` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.vm_vcpu_count` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.vm_memory_gb` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.vmfleet_admin_username` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.vmfleet_admin_password` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.warmup_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.test_iterations` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.monitoring_enabled` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.sample_interval_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.push_to_azure_monitor` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.log_analytics_shared_key` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.report_formats` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.report_title` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.report_author` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.include_raw_data` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.credential_source` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.log_level` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.log_retention_days` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_yml.log_max_file_size_mb` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_tenant_id` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.keyvault_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.keyvault_auth_method` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_cluster_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_cluster_domain` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_nodes_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_nodes_management_ip` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_nodes_storage_ip` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.azure_local_nodes_role` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.storage_csv_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.storage_collect_volume_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.storage_base_vhd_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_management_subnet` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_management_vlan_id` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_storage_subnet` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_storage_vlan_id` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_storage_rdma_enabled` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_compute_subnet` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.networking_compute_vlan_id` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_cluster_admin_username` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_cluster_admin_password` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_vmfleet_admin_username` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_vmfleet_admin_password` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_linux_ssh_username` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.credentials_linux_ssh_key_path` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.testing_default_tool` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.testing_default_profile` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.testing_duration_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.testing_warmup_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_diskspd_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_vm_count` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_vm_memory_gb` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_vm_processors` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_data_disk_size_gb` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_data_disk_count` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_block_size` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_write_ratio` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_random_ratio` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_outstanding_io` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_threads_per_vm` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_test_duration_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.vmfleet_warmup_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.hammerdb_db_server` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.hammerdb_db_type` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.hammerdb_db_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.hammerdb_warehouse_count` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.hammerdb_virtual_users` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.monitoring_log_analytics_workspace_id` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.monitoring_log_analytics_shared_key` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.monitoring_enable_real_time` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.monitoring_collection_interval_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.reporting_output_dir` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.reporting_format` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.reporting_include_charts` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.winrm_port` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.winrm_use_ssl` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.winrm_authentication` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.winrm_operation_timeout_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.tags_project` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.tags_environment` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.tags_workload` | loadtools | config_keys |
| `tools.loadtools.config_keys.config_variables_variables_example_yml.tags_solution` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_config_profiles_yml.profile_expected_thresholds_min_iops` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_config_profiles_yml.profile_expected_thresholds_max_lat_p99_ms` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_config_profiles_yml.profile_expected_thresholds_max_lat_mean_ms` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_config_profiles_yml.profile_expected_thresholds_min_throughput_mbps` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_config_profiles_yml.profile_expected_thresholds_max_retransmits_per_pair` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_config_profiles_yml.profile_expected_thresholds_max_throughput_variance_percent` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_config_profiles_yml.profile_expected_thresholds_min_throughput_mbps` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_config_profiles_yml.profile_expected_thresholds_max_jitter_ms` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_config_profiles_yml.profile_expected_thresholds_max_packet_loss_percent` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_config_profiles_yml.profile_expected_thresholds_min_tpm` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_config_profiles_yml.profile_expected_thresholds_min_nopm` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_config_profiles_yml.profile_expected_thresholds_min_cpu_bogo_ops_per_sec` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_config_profiles_yml.profile_expected_thresholds_min_hdd_bogo_ops_per_sec` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_config_profiles_yml.profile_expected_thresholds_min_vm_bogo_ops_per_sec` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_opt_in` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_hold_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_default_fault` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_allowed_faults` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_inject_after_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_measure_windows` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_failure_injection_requires_flags` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_config_profiles_yml.profile_expected_thresholds_degraded_max_iops_drop_percent` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_category` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_counter` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_condition` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_severity` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_message` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.alert_rules_cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.metadata_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.metadata_description` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_high_disk_wait_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_high_disk_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_high_disk_queue_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_high_cpu_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_high_iowait_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_low_memory_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_fio_monitoring_alerts_alert_rules_yml.rule_fio_network_saturation_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_category` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_counter` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_condition` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_severity` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_message` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.alert_rules_cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.metadata_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.metadata_description` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_low_throughput_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_interface_saturation_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_high_retransmits_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_high_cpu_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_interrupt_load_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_iperf_monitoring_alerts_alert_rules_yml.rule_iperf_low_memory_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_category` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_counter` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_condition` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_severity` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_message` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.alert_rules_cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.metadata_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.metadata_description` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_high_cpu_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_high_cpu_critical_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_low_memory_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_critical_memory_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_db_disk_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_log_disk_saturation_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_hammerdb_monitoring_alerts_alert_rules_yml.rule_hammerdb_network_high_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_category` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_counter` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_condition` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_severity` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_message` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.alert_rules_cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.metadata_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.metadata_description` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_cpu_throttling_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_system_hang_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_oom_risk_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_high_pagefile_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_disk_saturation_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_stress_ng_monitoring_alerts_alert_rules_yml.rule_stressng_disk_error_rate_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_name` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_category` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_counter` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_condition` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_severity` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_message` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.alert_rules_cooldown_seconds` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.metadata_version` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.metadata_description` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_high_disk_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_critical_disk_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_high_disk_queue_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_csv_write_latency_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_high_cpu_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_low_memory_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_memory_pressure_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_rdma_errors_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_tcp_retransmits_threshold` | loadtools | config_keys |
| `tools.loadtools.config_keys.tools_vmfleet_monitoring_alerts_alert_rules_yml.rule_high_network_queue_threshold` | loadtools | config_keys |
| `tools.ranger.config_keys.Modules_Private_20_Config_ps1.output_diagramFormat` | ranger | config_keys |
| `tools.ranger.config_keys.Modules_Private_20_Config_ps1.behavior_degradationMode` | ranger | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.displayName` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bmc_managerId` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bmc_systemId` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bmc_virtualMediaSlot` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bmc_usbBootOnce_status` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bmc_signalsStatus` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.bios_status` | ztp | config_keys |
| `tools.ztp.config_keys.config_oem_vendor_json.models_validatedBySimplifiedProvisioning` | ztp | config_keys |

### Older variables-file sections (1373 variables)

These registry sections (`compute`, `identity.accounts`, `azure_platform`, ...) describe the earlier variables file, not `infrastructure.yml`. The numbered deploy scripts under `scripts/deploy` read some of them. They are in the CSV (`kind` = `variables-file`).

| Section | Variables | read | placeholder | deprecated |
| --- | ---: | ---: | ---: | ---: |
| `azure_platform` | 73 | 0 | 73 | 0 |
| `cluster_shared_volumes` | 15 | 0 | 15 | 0 |
| `compute` | 390 | 0 | 388 | 2 |
| `devops` | 8 | 0 | 6 | 2 |
| `identity` | 104 | 0 | 104 | 0 |
| `infrastructure_scenarios` | 1 | 0 | 1 | 0 |
| `marketplace_images` | 9 | 0 | 9 | 0 |
| `networking` | 522 | 0 | 518 | 4 |
| `operations` | 92 | 2 | 90 | 0 |
| `security` | 93 | 0 | 91 | 2 |
| `site` | 22 | 0 | 22 | 0 |
| `storage_accounts` | 33 | 0 | 33 | 0 |
| `tags` | 11 | 11 | 0 | 0 |

## The map: every key of infrastructure.yml

Grouped by section, in the order of the file. `req`: yes when the registry marks the key required (the schema has conditional rules on top of this; see [VARIABLES.md](VARIABLES.md)).

### _metadata

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `_metadata.schema_version` | string, required | operator | ztp; os_configuration; deployment; monitoring; trailwright | arm-deployment; infrastructure-helpers; os-configuration; sonar; ztp |  | read |
| `_metadata.scope` | default `full`, one of `full`, `ztp`, `trailwright`, `surveyor`, `os_configuration`, `deployment`, ... (17) | operator; default | ztp; trailwright | infrastructure-helpers |  | read |
| `_metadata.file_version` | string | operator | trailwright |  |  | placeholder |
| `_metadata.last_updated` | string (date) | operator |  |  |  | placeholder |
| `_metadata.generated_by` | string | operator | trailwright |  |  | placeholder |
| `_metadata.notes` | string | operator |  |  |  | placeholder |

### azure

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `azure.tenant_id` | string (guid), required | operator; Trailwright | ztp; os_configuration; deployment; cicd_infra; trailwright; ansible; terraform; ranger; beacon; loadtools | arm-deployment; cicd-infra; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM tenantId; OS ArcRegistration | read |
| `azure.location` | string (azure_region), required | operator; Trailwright | ztp; os_configuration; deployment; cicd_infra; monitoring; trailwright; ansible; terraform; beacon; loadtools | arm-deployment; cicd-infra; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM location; OS ArcRegistration; Gate NW-005 | read |
| `azure.subscription_id` | string (guid), required | operator; Trailwright | ztp; os_configuration; deployment; cicd_infra; monitoring; trailwright; ansible; terraform; ranger; beacon; loadtools | arm-deployment; cicd-infra; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; OS ArcRegistration; Sonar subscriptionId | read |
| `azure.resource_group` | string (resource_group), required | operator; Trailwright | ztp; os_configuration; deployment; cicd_infra; monitoring; trailwright; ansible; terraform; ranger; beacon; loadtools | arm-deployment; cicd-infra; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; OS ArcRegistration; Sonar resourceGroup | read |
| `azure.hci_resource_provider_object_id` | string (guid) | operator; Trailwright | ztp; deployment; trailwright; terraform | arm-deployment; pre-cluster-verification; ztp | ARM hciResourceProviderObjectID | read |
| `azure.custom_location` | string | operator; Trailwright | deployment; trailwright; loadtools; terraform | arm-deployment; toolkit-legacy-scripts | ARM customLocation | read |
| `azure.automation_identity.type` | string, required, one of `managed_identity`, `service_principal` | operator; Trailwright | cicd_infra; trailwright | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.name` | string, required | operator; Trailwright | cicd_infra; trailwright; terraform | cicd-infra; toolkit-legacy-scripts |  | read |
| `azure.automation_identity.client_id` | string (guid) | operator | cicd_infra; ansible | cicd-infra; toolkit-legacy-scripts |  | read |
| `azure.automation_identity.certificate_thumbprint` | string | operator | deployment; ztp | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.object_id` | string (guid) | operator | terraform | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.subscription_id` | string (guid) | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.resource_group` | string (resource_group) | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.resource_group_roles[].resource_group` | string (resource_group), required | operator | terraform |  |  | placeholder |
| `azure.automation_identity.resource_group_roles[].roles` | array, required | operator | terraform |  |  | placeholder |
| `azure.automation_identity.federated_credential.name` | string | operator | deployment; terraform | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.federated_credential.issuer` | string | operator | deployment; terraform | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.federated_credential.subject` | string | operator | deployment; terraform | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.federated_credential.audience` | string | operator | deployment; terraform | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.certificate.key_vault` | string (key_vault_name) | operator | deployment | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.certificate.name` | string | operator | deployment | toolkit-legacy-scripts |  | read |
| `azure.automation_identity.certificate.validity_months` | integer | operator | deployment | toolkit-legacy-scripts |  | read |
| `azure.arc_registration_identity.name` | string | operator | deployment |  |  | placeholder |
| `azure.arc_registration_identity.object_id` | string (guid) | operator | deployment | toolkit-legacy-scripts |  | read |
| `azure.arc_registration_identity.principal_type` | string, one of `User`, `ServicePrincipal` | operator | deployment | toolkit-legacy-scripts |  | read |
| `azure.role_sets.deployment` | array | operator | deployment |  |  | placeholder |
| `azure.role_sets.deployment_subscription` | array | operator | deployment |  |  | placeholder |
| `azure.role_sets.arc_registration` | array | operator | deployment |  |  | placeholder |
| `azure.role_sets.arb_deployment` | array | operator | deployment |  |  | placeholder |
| `azure.role_sets.hci_resource_provider` | array | operator | deployment |  |  | placeholder |

### cluster

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `cluster.name` | string (netbios_name), required | operator; Trailwright | os_configuration; deployment; monitoring; trailwright; ansible; ranger; beacon; s2d_cartographer; loadtools; terraform | arm-deployment; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | ARM clusterName; customLocation; OS RemoteManagement; Sonar clusterName | read |
| `cluster.naming_prefix` | string, default `hci` | operator; Trailwright; default | deployment; trailwright; terraform | arm-deployment | ARM namingPrefix | read |
| `cluster.deployment_mode` | string, default `validate`, one of `validate`, `deploy` | operator; Trailwright; default | deployment; trailwright | arm-deployment | ARM deploymentMode | read |
| `cluster.witness.type` | string, required, one of `cloud`, `file_share`, `none` | operator; Trailwright | deployment; trailwright; ranger | arm-deployment; infrastructure-helpers; toolkit-legacy-scripts | ARM clusterWitnessStorageAccountName; witnessType | read |
| `cluster.witness.storage_account` | string (storage_account_name) | operator; Trailwright | deployment; trailwright; terraform | arm-deployment; infrastructure-helpers; toolkit-legacy-scripts | ARM clusterWitnessStorageAccountName | read |
| `cluster.witness.path` | string | operator; Trailwright | trailwright | infrastructure-helpers |  | read |
| `cluster.key_vault.name` | string (key_vault_name), required | operator; Trailwright | deployment; trailwright; terraform; beacon; loadtools | arm-deployment; toolkit-legacy-scripts | ARM keyVaultName | read |
| `cluster.key_vault.create_new` | boolean, default `true` | operator; Trailwright; default | deployment; trailwright; terraform | arm-deployment; toolkit-legacy-scripts | ARM createNewKeyVault | read |
| `cluster.key_vault.soft_delete_retention_days` | integer, default `30` | operator; default | deployment; trailwright; terraform | arm-deployment | ARM softDeleteRetentionDays | read |
| `cluster.diagnostics.storage_account` | string (storage_account_name) | operator; Trailwright | deployment; trailwright | arm-deployment; toolkit-legacy-scripts | ARM diagnosticStorageAccountName | read |
| `cluster.diagnostics.logs_retention_days` | integer, default `30` | operator; default | deployment; trailwright | arm-deployment | ARM logsRetentionInDays | read |
| `cluster.diagnostics.storage_account_type` | string, default `Standard_LRS` | operator; default | deployment; trailwright | arm-deployment | ARM storageAccountType | read |

### deployment

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `deployment.validate_timeout_minutes` | integer, default `90` | operator; default | deployment | cicd-infra |  | read |
| `deployment.deploy_timeout_minutes` | integer, default `360` | operator; default | deployment | cicd-infra |  | read |
| `deployment.poll_seconds` | integer, default `15` | operator; default | deployment |  |  | validated-only |
| `deployment.poll_max_seconds` | integer, default `120` | operator; default | deployment |  |  | validated-only |
| `deployment.approval` | string, default `stop`, one of `stop`, `none` | operator; default | deployment |  |  | validated-only |
| `deployment.resume` | boolean, default `false` | operator; default | deployment |  |  | placeholder |
| `deployment.require_os_configuration_report` | boolean, default `false` | operator; default | deployment |  |  | placeholder |
| `deployment.skip_preconditions` | array, one of `AzureContext`, `ResourceGroup`, `ResourceProviders`, `Permissions`, `NamesAvailable`, `KeyVaultSecrets`, ... (17) | operator | deployment |  |  | placeholder |
| `deployment.acknowledge_known_issues` | array | operator | deployment |  |  | validated-only |
| `deployment.deployment_settings_api_version` | string | operator | deployment |  |  | placeholder |
| `deployment.solution_version` | string | operator | deployment; os_configuration; trailwright; ranger | arm-deployment; os-configuration; pre-cluster-verification | OS ArcRegistration; Gate ND-004; SB-006 (named) | read |
| `deployment.sbe_catalog_path` | string | operator | deployment |  |  | placeholder |
| `deployment.pre_cluster_verification_max_age_hours` | integer, default `4` | operator; default | deployment |  |  | placeholder |
| `deployment.verification_min_memory_gib` | integer, default `32` | operator; default | deployment |  |  | placeholder |
| `deployment.verification_min_boot_disk_gb` | integer, default `200` | operator; default | deployment |  |  | placeholder |
| `deployment.verification_min_data_disk_gb` | integer, default `500` | operator; default | deployment |  |  | placeholder |
| `deployment.verification_min_link_gbps` | integer, default `10` | operator; default | deployment |  |  | placeholder |
| `deployment.verification_max_clock_skew_seconds` | integer, default `300` | operator; default | deployment |  |  | placeholder |
| `deployment.pre_cluster_verification_report_directory` | string | operator | deployment; monitoring |  |  | placeholder |
| `deployment.events_directory` | string | operator | os_configuration; deployment; monitoring; trailwright | infrastructure-helpers |  | read |
| `deployment.register_resource_providers` | boolean, default `false` | operator; default | deployment |  |  | placeholder |

### devops

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `devops.platform` | string, required, one of `github`, `gitlab`, `azure_devops` | operator; Trailwright | cicd_infra; ansible; terraform; trailwright | cicd-infra |  | read |
| `devops.url` | string | operator | cicd_infra; ansible; terraform | cicd-infra |  | read |
| `devops.organization` | string | operator; Trailwright | cicd_infra; ansible; terraform; trailwright | cicd-infra |  | read |
| `devops.project` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.api_token` | string (kv_ref) | operator; Key Vault ref | cicd_infra | cicd-infra |  | read |
| `devops.subscription` | string | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.resource_group` | string (resource_group) | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.create_resource_group` | boolean, default `false` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.repository.name` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.repository.template` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.repository.visibility` | string, default `private`, one of `private`, `internal` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.repository.default_branch` | string, default `main` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.settings.required_approvals` | integer, default `2` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.settings.reviewers` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.settings.squash_only` | boolean, default `true` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.settings.secret_scanning` | boolean, default `true` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.settings.resolve_conversations` | boolean, default `true` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.settings.required_status_checks` | array | operator | cicd_infra | cicd-infra |  | read |
| `devops.environments[].name` | string, required | operator | cicd_infra | cicd-infra |  | read |
| `devops.environments[].approval_required` | boolean, default `false` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.environments[].approvers` | array | operator | cicd_infra | cicd-infra |  | read |
| `devops.environments[].wait_minutes` | integer, default `0` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.environments[].deployment_branch` | string, default `main` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.runner_label` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.ztp` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.os_configuration` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.os_configuration_clear_storage` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.arm_deployment` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.cicd_infra` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.terraform_deployment` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.environments.operations` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.schedules.check_for_updates` | string, default `17 4 * * *` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.service_connection` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.variable_group` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.infrastructure_file` | string, default `config/infrastructure.yml` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.handoff_path` | string, default `ztp-state` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.ansible_runner_label` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.ztp_runner_label` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.ztp_repository` | string, default `AzureLocal/azurelocal-ztp` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.ztp_ref` | string, default `main` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.terraform` | string, default `1.16.3` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.python` | string, default `3.12` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.ansible_core` | string, default `2.21.5` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.ansible_lint` | string, default `26.10.1` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.az_powershell` | string, default `16.3.0` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.pipelines.tool_versions.powershell_yaml` | string, default `0.4.12` | operator; default | cicd_infra | cicd-infra; toolkit-legacy-scripts |  | read |
| `devops.pipelines.tool_versions.az_keyvault` | string, default `6.6.1` | operator; default | cicd_infra | cicd-infra; toolkit-legacy-scripts |  | read |
| `devops.authentication.method` | string, default `oidc`, one of `oidc` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.authentication.roles` | array | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.authentication.grant_graph_role_management` | boolean, default `false` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.authentication.register_encryption_at_host` | boolean, default `true` | operator; default | cicd_infra | cicd-infra |  | read |
| `devops.runners[].name` | string, required | operator | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].os_type` | string, required, one of `linux`, `windows` | operator | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].purpose` | string, default `general`, one of `general`, `ztp` | operator; default | deployment; cicd_infra; ansible; terraform | cicd-infra |  | read |
| `devops.runners[].count` | integer, default `1` | operator; default | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].compute_type` | string, default `vm`, one of `vm`, `vmss` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].size` | string | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].labels` | array | operator | cicd_infra; ansible; terraform | cicd-infra |  | read |
| `devops.runners[].registration_secret` | string (kv_ref) | operator; Key Vault ref | cicd_infra; ansible; terraform | cicd-infra |  | read |
| `devops.runners[].pool` | string | operator | cicd_infra; ansible; terraform | cicd-infra |  | read |
| `devops.runners[].private_ips` | array | operator | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].subnet.name` | string, required | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].subnet.prefix` | string (cidr), required | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].data_disk_gb` | integer, default `0` | operator; default | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].admin_ssh_public_key` | string | operator | cicd_infra | cicd-infra |  | read |
| `devops.runners[].admin_username` | string, default `runneradmin` | operator; default | cicd_infra; terraform; ansible | cicd-infra |  | read |
| `devops.runners[].identity_client_id` | string (guid) | operator | cicd_infra; ansible |  |  | placeholder |
| `devops.runners[].nsg_name` | string | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].managed_identity_name` | string | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].windows_admin_password_secret` | string (kv_ref) | operator; Key Vault ref | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].zones` | array, one of `1`, `2`, `3` | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].os_disk_size_gb` | integer | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].os_disk_type` | string, default `Premium_LRS`, one of `Standard_LRS`, `StandardSSD_LRS`, `StandardSSD_ZRS`, `Premium_LRS`, `Premium_ZRS` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].os_disk_caching` | string, default `ReadWrite`, one of `None`, `ReadOnly`, `ReadWrite` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].data_disk_caching` | string, default `ReadWrite`, one of `None`, `ReadOnly`, `ReadWrite` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].encryption_at_host` | boolean, default `false` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].image.publisher` | string, required | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].image.offer` | string, required | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].image.sku` | string, required | operator | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runners[].image.version` | string, default `latest` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `devops.runner_network.vnet_name` | string | operator | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.address_space` | array | operator | cicd_infra; terraform |  |  | validated-only |
| `devops.runner_network.dns_servers` | array | operator | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.hub_peering.enabled` | boolean, default `false` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.hub_network` | string | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.hub_vnet_id` | string | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.use_remote_gateways` | boolean, default `true` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.create_hub_side` | boolean, default `true` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.spoke_name` | string | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.hub_peering.hub_name` | string | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_network.reachable_cidrs` | array | operator | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.reachable_tcp_ports` | array, default `[22, 443, 445, 3389, 5985, 5986]` | operator; default | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.bmc_cidrs` | array | operator | cicd_infra; terraform |  |  | validated-only |
| `devops.runner_network.admin_source_cidrs` | array | operator | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.allow_internet_https` | boolean, default `true` | operator; default | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.allow_internet_http` | boolean, default `true` | operator; default | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_network.allow_icmp` | boolean, default `true` | operator; default | cicd_infra; terraform |  |  | placeholder |
| `devops.runner_access.resource_groups` | array | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.rbac_administrator` | boolean, default `true` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.rbac_delegable_role_ids` | array | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.arc_run_command` | boolean, default `true` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.key_vaults` | array | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.additional_role_assignments[].name` | string, required | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.additional_role_assignments[].scope` | string, required | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner_access.additional_role_assignments[].role_definition_name` | string, required | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.runner.name` | string, required | operator; Trailwright | cicd_infra; trailwright |  |  | placeholder |
| `devops.runner.type` | string, required, one of `vm`, `container_app`, `existing` | operator; Trailwright | cicd_infra; trailwright |  |  | placeholder |
| `devops.runner.subscription` | string | operator | cicd_infra |  |  | placeholder |
| `devops.runner.resource_group` | string (resource_group) | operator | cicd_infra |  |  | placeholder |
| `devops.runner.network` | string | operator | cicd_infra |  |  | placeholder |
| `devops.runner.subnet` | string | operator | cicd_infra |  |  | placeholder |
| `devops.runner.private_ip` | string (ipv4) | operator | cicd_infra |  |  | placeholder |
| `devops.runner.size` | string | operator | cicd_infra |  |  | placeholder |
| `devops.runner.labels` | array | operator | cicd_infra |  |  | placeholder |
| `devops.runner.registration_token` | string (kv_ref) | operator; Key Vault ref | cicd_infra |  |  | placeholder |
| `devops.state.subscription_id` | string (guid) | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.key` | string, default `cicd-infra.tfstate` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.storage_account` | string (storage_account_name) | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.container` | string, default `tfstate` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.resource_group` | string (resource_group) | operator | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.azure_local_key` | string, default `azure-local.tfstate` | operator; default | cicd_infra; terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.replication_type` | string, default `GRS`, one of `LRS`, `ZRS`, `GRS`, `RAGRS`, `GZRS`, `RAGZRS` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.public_network_access` | boolean, default `false` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.allowed_ip_ranges` | array | operator | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.versioning` | boolean, default `true` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.blob_soft_delete_days` | integer, default `30` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.container_soft_delete_days` | integer, default `30` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |
| `devops.state.network_bypass` | array, default `[AzureServices, Logging, Metrics]`, one of `AzureServices`, `Logging`, `Metrics`, `None` | operator; default | terraform | (part: cicd-infra) |  | read-as-part |

### disconnected

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `disconnected.role` | string, required, one of `management`, `workload` | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.base_path` | string | operator | trailwright |  |  | placeholder |
| `disconnected.domain_suffix` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.ingress.ip_address` | string (ipv4) | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.ingress.gateway` | string (ipv4) | operator | trailwright |  |  | placeholder |
| `disconnected.ingress.prefix_length` | integer | operator | trailwright |  |  | placeholder |
| `disconnected.management.ip_address` | string (ipv4) | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.management.gateway` | string (ipv4) | operator |  |  |  | placeholder |
| `disconnected.management.prefix_length` | integer | operator | trailwright |  |  | placeholder |
| `disconnected.dns_server` | string (ipv4) | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.time_servers` | array | operator | trailwright |  |  | placeholder |
| `disconnected.identity.authority` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.identity.client_id` | string | operator | trailwright |  |  | placeholder |
| `disconnected.identity.root_operator_upn` | string | operator | trailwright |  |  | placeholder |
| `disconnected.identity.ldap_server` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `disconnected.identity.ldaps` | boolean | operator | trailwright |  |  | placeholder |
| `disconnected.identity.sync_group_identifier` | string | operator | trailwright |  |  | placeholder |
| `disconnected.operator_subscription_name` | string | operator | trailwright |  |  | placeholder |
| `disconnected.resource_group` | string | operator | trailwright |  |  | placeholder |
| `disconnected.internal_ca` | boolean | operator; Trailwright | trailwright |  |  | placeholder |

### environment

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `environment.name` | string, required | operator; Trailwright | trailwright; ranger |  |  | placeholder |
| `environment.type` | string, required, one of `lab`, `demo`, `poc`, `dev`, `test`, `stg`, ... (7) | operator; Trailwright | trailwright |  |  | placeholder |
| `environment.owner` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `environment.description` | string | operator; Trailwright | trailwright |  |  | placeholder |

### extensions

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `extensions` | object | operator |  |  |  | placeholder |

### hardware

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `hardware.vendor` | string, required | operator; Trailwright | ztp; os_configuration; deployment; discovery; trailwright; beacon | arm-deployment; discovery; infrastructure-helpers; os-configuration; toolkit-legacy-scripts; ztp | OS Drivers; Sbe | read |
| `hardware.model` | string, required | operator; Trailwright | ztp; os_configuration; discovery; trailwright; draftsman | discovery; pre-cluster-verification; toolkit-legacy-scripts; ztp | Gate SB-001; SB-002; SB-003; SB-004; SB-005; SB-006; SB-007 | read |
| `hardware.cpu_cores` | integer | operator; Trailwright | discovery; trailwright; surveyor | discovery; pre-cluster-verification | Gate ND-008 | read |
| `hardware.memory_gib` | integer | operator; Trailwright | discovery; trailwright; surveyor | discovery; pre-cluster-verification | Gate ND-008 | read |
| `hardware.gpu.enabled` | boolean | operator; Trailwright | discovery; trailwright | discovery; infrastructure-helpers; toolkit-legacy-scripts |  | read |
| `hardware.gpu.model` | string | operator; Trailwright | discovery; trailwright | discovery |  | read |
| `hardware.gpu.count_per_node` | integer | operator | discovery | discovery; toolkit-legacy-scripts |  | read |
| `hardware.gpu.mode` | string, one of `DDA`, `GPU-P` | operator; default |  | toolkit-legacy-scripts |  | read |
| `hardware.bmc.username` | string, required | operator; Trailwright | ztp; discovery; trailwright; ranger | discovery; ztp |  | read |
| `hardware.bmc.password` | string (kv_ref), required | operator; Trailwright; Key Vault ref | ztp; discovery; trailwright; ranger | discovery; ztp |  | read |
| `hardware.bmc.rfs_write_attribute` | boolean | operator | ztp; discovery | ztp |  | read |
| `hardware.bmc.verify_certificate` | boolean, default `false` | operator; default | ztp; discovery; trailwright | discovery; ztp |  | read |
| `hardware.inventory.output_directory` | string, default `hardware-inventory` | operator; default | discovery | discovery |  | read |
| `hardware.inventory.file_name_prefix` | string, default `hardware-inventory` | operator; default | discovery | discovery |  | read |
| `hardware.inventory.format` | string, default `json`, one of `json`, `yaml` | operator; default | discovery | discovery |  | read |
| `hardware.inventory.timeout_seconds` | integer, default `60` | operator; default | discovery | discovery |  | read |
| `hardware.discovery.output_directory` | string | operator | discovery; monitoring; beacon | infrastructure-helpers |  | read |
| `hardware.bios.*` | string | operator | ztp | discovery |  | read |
| `hardware.bios_during_provisioning.*` | string | operator | ztp | (part: infrastructure-helpers; ztp) |  | read-as-part |
| `hardware.sbe.publisher` | string | operator | os_configuration; deployment; trailwright | toolkit-legacy-scripts | ARM sbePublisher; Gate SB-004 (named) | read |
| `hardware.sbe.family` | string | operator | os_configuration; deployment; trailwright | toolkit-legacy-scripts | ARM sbeFamily; Gate SB-003 (named); SB-004 (named) | read |
| `hardware.sbe.version` | string | operator; Trailwright | os_configuration; deployment; trailwright | toolkit-legacy-scripts | ARM sbeVersion; Gate SB-003 (named); SB-004 (named) | read |
| `hardware.sbe.manifest_source` | string | operator | deployment; trailwright | (part: ztp) | ARM sbeManifestSource | read-as-part |
| `hardware.sbe.manifest_creation_date` | string | operator | deployment; trailwright | (part: ztp) | ARM sbeManifestCreationDate | read-as-part |
| `hardware.sbe.bundle_path` | string | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; os-configuration; toolkit-legacy-scripts | OS Drivers; Sbe | read |
| `hardware.sbe.requirement` | string, default `vendor`, one of `required`, `not_applicable`, `vendor` | operator; Trailwright; default | os_configuration; deployment; trailwright | arm-deployment; os-configuration; toolkit-legacy-scripts | OS Drivers; Sbe; Gate SB-001 (named); SB-007 (named) | read |
| `hardware.sbe.not_applicable_reason` | string | operator; Trailwright | os_configuration; deployment; trailwright | toolkit-legacy-scripts | Gate SB-001 (named) | read |
| `hardware.sbe.source_path` | string | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; os-configuration; toolkit-legacy-scripts | OS Drivers; Sbe; Gate SB-001 (named); SB-002 (named) | read |
| `hardware.sbe.source_username` | string | operator; Trailwright | os_configuration; deployment; trailwright | toolkit-legacy-scripts | Gate SB-002 (named) | read |
| `hardware.sbe.source_password` | string (kv_ref) | operator; Trailwright; Key Vault ref | os_configuration; deployment; trailwright | toolkit-legacy-scripts |  | read |
| `hardware.sbe.package_sha256` | string | operator; Trailwright | os_configuration; deployment; trailwright | toolkit-legacy-scripts | Gate SB-004 (named) | read |
| `hardware.sbe.package_size_bytes` | integer | operator; Trailwright | os_configuration; deployment; trailwright | toolkit-legacy-scripts | Gate SB-004 (named) | read |
| `hardware.sbe.delivery` | string, default `winrm_copy`, one of `winrm_copy`, `node_pull`, `skip` | operator; Trailwright; default | os_configuration; trailwright | os-configuration | OS Drivers; Sbe; Gate SB-007 (named) | read |
| `hardware.sbe.node_pull_url` | string | operator; Trailwright | os_configuration; trailwright | os-configuration | OS Drivers; Sbe | read |
| `hardware.sbe.allow_unvalidated` | boolean | operator; Trailwright | trailwright | (part: ztp) |  | read-as-part |
| `hardware.sbe.partner_properties[].name` | string, required | operator | deployment | arm-deployment |  | read |
| `hardware.sbe.partner_properties[].value` | string | operator | deployment | arm-deployment |  | read |
| `hardware.sbe.partner_credentials[].secret_name` | string, required | operator | deployment | arm-deployment |  | read |
| `hardware.sbe.partner_credentials[].secret` | string (kv_ref), required | operator; Key Vault ref | deployment | arm-deployment |  | read |
| `hardware.network_cards[].label` | string | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].make` | string | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].model` | string | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].ports[].name` | string, required | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].ports[].speed_gbps` | number | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].ports[].rdma` | string, one of `none`, `iwarp`, `roce`, `roce_v2` | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.network_cards[].ports[].role` | string | operator | os_configuration; trailwright |  |  | placeholder |
| `hardware.drives.capacity.media` | string, one of `nvme`, `ssd`, `hdd` | operator | discovery; trailwright; surveyor | toolkit-legacy-scripts |  | read |
| `hardware.drives.capacity.count` | integer | operator | discovery; trailwright; surveyor | pre-cluster-verification | Gate ST-001 | read |
| `hardware.drives.capacity.size_tb` | number | operator | discovery; trailwright; surveyor | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.drives.capacity.model` | string | operator | discovery; trailwright | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.drives.cache.media` | string, one of `nvme`, `ssd`, `hdd` | operator | discovery; trailwright; surveyor | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.drives.cache.count` | integer | operator | discovery; trailwright; surveyor | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.drives.cache.size_tb` | number | operator | discovery; trailwright; surveyor | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.drives.cache.model` | string | operator | discovery; trailwright | (part: discovery; infrastructure-helpers) |  | read-as-part |
| `hardware.boot_drives.type` | string, one of `boss`, `raid`, `single`, `other` | operator | discovery |  |  | placeholder |
| `hardware.boot_drives.count` | integer | operator | discovery |  |  | placeholder |
| `hardware.boot_drives.size_gb` | number | operator | discovery |  |  | placeholder |
| `hardware.boot_drives.model` | string | operator | discovery |  |  | placeholder |

### identity

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `identity.active_directory.domain_fqdn` | string, required | operator; Trailwright | os_configuration; deployment; trailwright; ansible; ranger; beacon; s2d_cartographer; loadtools; terraform | arm-deployment; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM domainFqdn; OS DomainJoin; RemoteManagement | read |
| `identity.active_directory.netbios_name` | string (netbios_name) | operator; Trailwright | os_configuration; deployment; monitoring; ansible; trailwright; beacon; s2d_cartographer | os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | OS DomainJoin; RemoteManagement | read |
| `identity.active_directory.ou_path` | string, required | operator; Trailwright | os_configuration; deployment; trailwright; ansible; terraform | arm-deployment; discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM adouPath; OS DomainJoin | read |
| `identity.active_directory.lcm_user.username` | string, required | operator; Trailwright | os_configuration; deployment; trailwright; ansible; s2d_cartographer; terraform | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM AzureStackLCMAdminUsername; OS DomainJoin; RemoteManagement | read |
| `identity.active_directory.lcm_user.password` | string (kv_ref), required | operator; Trailwright; Key Vault ref | os_configuration; deployment; trailwright; ansible; s2d_cartographer; terraform | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM AzureStackLCMAdminPassword; OS RemoteManagement; ~DomainJoin | read |
| `identity.active_directory.domain_join_account.username` | string, required | operator | os_configuration; monitoring; ansible | os-configuration; sonar; toolkit-legacy-scripts | OS DomainJoin | read |
| `identity.active_directory.domain_join_account.password` | string (kv_ref), required | operator; Key Vault ref | os_configuration; monitoring; ansible | os-configuration; sonar; toolkit-legacy-scripts | OS DomainJoin | read |
| `identity.active_directory.break_glass_account.username` | string, required | operator | ad_preparation | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.break_glass_account.display_name` | string | operator | ad_preparation | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.break_glass_account.password` | string (kv_ref), required | operator; Key Vault ref | ad_preparation | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.local_admin_members` | array | operator | os_configuration | os-configuration | OS DomainJoin; LocalAdmin | read |
| `identity.active_directory.join_options.node_placement` | string, default `cluster_ou`, one of `default_container`, `cluster_ou` | operator; default | os_configuration | os-configuration; pre-cluster-verification | OS DomainJoin | read |
| `identity.active_directory.join_options.join_timing` | string, default `os_configuration`, one of `os_configuration`, `deployment` | operator; default | os_configuration; deployment; monitoring | os-configuration; pre-cluster-verification | OS DomainJoin | read |
| `identity.active_directory.join_options.allow_ou_move` | boolean, default `false` | operator; default | os_configuration | os-configuration | OS DomainJoin | read |
| `identity.active_directory.domain_controllers` | array | operator; Trailwright | os_configuration; trailwright; beacon | discovery; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS DomainJoin; Gate NW-015 | read |
| `identity.active_directory.use_gmsa` | boolean, default `false` | operator; default | deployment | pre-cluster-verification | OS ~DomainJoin | read |
| `identity.active_directory.dns_secure_dynamic_updates` | boolean | operator | deployment | pre-cluster-verification; toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.precreate_computer_objects` | boolean, default `false` | operator; default | deployment; ansible | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.create_parent_ous` | boolean, default `false` | operator; default | ad_preparation | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.forest_functional_level` | string, default `WinThreshold`, one of `WinThreshold`, `Win2025` | operator; default | ansible |  | OS ~DomainJoin | placeholder |
| `identity.active_directory.domain_functional_level` | string, default `WinThreshold`, one of `WinThreshold`, `Win2025` | operator; default | ansible |  | OS ~DomainJoin | placeholder |
| `identity.active_directory.dns_forwarders` | array | operator | ansible |  | OS ~DomainJoin | placeholder |
| `identity.active_directory.security_groups[].name` | string, required | operator | os_configuration; trailwright | os-configuration; toolkit-legacy-scripts | OS DomainJoin | read |
| `identity.active_directory.security_groups[].purpose` | string | operator | os_configuration; trailwright | os-configuration; toolkit-legacy-scripts | OS DomainJoin | read |
| `identity.active_directory.security_groups[].members` | array | operator |  | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.active_directory.security_groups[].local_groups` | array | operator | os_configuration | toolkit-legacy-scripts | OS ~DomainJoin | read |
| `identity.local_admin.username` | string, required | operator; Trailwright | os_configuration; deployment; monitoring; trailwright; s2d_cartographer; terraform | arm-deployment; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | ARM localAdminUserName; OS LocalAdmin | read |
| `identity.local_admin.username_secret` | string (kv_ref) | operator; Key Vault ref | deployment | pre-cluster-verification | OS ~LocalAdmin | read |
| `identity.local_admin.password` | string (kv_ref), required | operator; Trailwright; Key Vault ref | os_configuration; deployment; trailwright; ansible; s2d_cartographer; terraform | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM localAdminPassword; OS LocalAdmin | read |
| `identity.local_identity.dns_server_config` | string, required, one of `use_dns_server`, `use_forwarder` | operator; Trailwright | deployment; trailwright | arm-deployment; pre-cluster-verification | ARM dnsServerConfig | read |
| `identity.local_identity.dns_zone` | string | operator; Trailwright | deployment; trailwright | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM dnsZones | read |
| `identity.local_identity.dns_forwarders` | array | operator; Trailwright | deployment; trailwright | arm-deployment; pre-cluster-verification | ARM dnsZones | read |
| `identity.entra.groups[].name` | string, required | operator | trailwright; terraform | toolkit-legacy-scripts |  | read |
| `identity.entra.groups[].purpose` | string | operator | trailwright; terraform | toolkit-legacy-scripts |  | read |
| `identity.entra.groups[].roles` | array | operator |  | toolkit-legacy-scripts |  | read |
| `identity.entra.groups[].scope` | string | operator | trailwright | toolkit-legacy-scripts |  | read |
| `identity.entra.pim.eligible_assignments[].group` | string, required | operator | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.pim.eligible_assignments[].role` | string, required | operator | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.pim.eligible_assignments[].max_activation_hours` | integer, default `8` | operator; default | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.pim.eligible_assignments[].require_justification` | boolean, default `true` | operator; default | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.pim.eligible_assignments[].require_approval` | boolean, default `false` | operator; default | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.conditional_access.policies[].name` | string, required | operator | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.conditional_access.policies[].state` | string, default `enabledForReportingButNotEnforced`, one of `enabled`, `disabled`, `enabledForReportingButNotEnforced` | operator; default | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.conditional_access.policies[].include_groups` | array, required | operator | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.conditional_access.policies[].exclude_groups` | array | operator | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |
| `identity.entra.conditional_access.policies[].require_mfa` | boolean, default `true` | operator; default | deployment | (part: toolkit-legacy-scripts) |  | read-as-part |

### key_vaults

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `key_vaults[].name` | string (key_vault_name), required | operator | ztp; os_configuration; deployment; monitoring; discovery; cicd_infra; trailwright; ansible; terraform; ranger; s2d_cartographer; loadtools | arm-deployment; cicd-infra; pre-cluster-verification; toolkit-legacy-scripts; ztp |  | read |
| `key_vaults[].subscription_id` | string (guid), required | operator | ztp; os_configuration; deployment; monitoring; discovery; cicd_infra; trailwright; terraform; ranger; s2d_cartographer | arm-deployment; cicd-infra; pre-cluster-verification |  | read |
| `key_vaults[].resource_group` | string (resource_group), required | operator | ztp; os_configuration; deployment; monitoring; discovery; cicd_infra; trailwright; terraform; ranger; s2d_cartographer | arm-deployment; cicd-infra; pre-cluster-verification |  | read |
| `key_vaults[].purpose` | string | operator | cicd_infra; trailwright; loadtools |  |  | placeholder |
| `key_vaults[].soft_delete_retention_days` | integer, default `90` | operator; default | deployment; terraform |  |  | placeholder |
| `key_vaults[].allowed_ip_ranges` | array | operator | terraform |  |  | placeholder |

### landing_zone

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `landing_zone.management_groups[].name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.management_groups[].display_name` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.management_groups[].parent` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.management_groups[].role` | string, one of `root`, `platform`, `identity`, `connectivity`, `management`, `security`, ... (7) | operator | terraform |  |  | placeholder |
| `landing_zone.subscriptions[].name` | string, required | operator | cicd_infra; trailwright; terraform | cicd-infra; toolkit-legacy-scripts |  | read |
| `landing_zone.subscriptions[].id` | string (guid) | operator | cicd_infra; trailwright; terraform | cicd-infra; toolkit-legacy-scripts |  | read |
| `landing_zone.subscriptions[].role` | string, required, one of `connectivity`, `identity`, `management`, `security`, `devops`, `workload`, ... (7) | operator | cicd_infra; trailwright; terraform | cicd-infra |  | read |
| `landing_zone.subscriptions[].management_group` | string | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.subscriptions[].billing_scope` | string | operator |  |  |  | validated-only |
| `landing_zone.subscriptions[].workload` | string, default `Production`, one of `Production`, `DevTest` | operator; default |  |  |  | placeholder |
| `landing_zone.resource_groups[].name` | string (resource_group), required | operator | cicd_infra; terraform; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.resource_groups[].subscription` | string | operator | cicd_infra; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.resource_groups[].location` | string (azure_region) | operator | cicd_infra; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.resource_groups[].purpose` | string | operator | cicd_infra; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.resource_groups[].tags.*` | string | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].name` | string, required | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].scope` | string, default `subscription`, one of `subscription`, `resource_group` | operator; default | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].subscription` | string | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].resource_group` | string (resource_group) | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].amount` | number, required | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].time_grain` | string, default `Monthly`, one of `Monthly`, `Quarterly`, `Annually` | operator; default | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].start_date` | string (date) | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].end_date` | string (date) | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].thresholds` | array, default `[80, 100]` | operator; default | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].forecast_thresholds` | array | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.budgets[].contact_emails` | array, required | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.policy.required_tags` | array | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.policy.management_group` | string | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.policy.assignments[].name` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.assignments[].policy_definition_id` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.assignments[].display_name` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.assignments[].description` | string | operator | terraform |  |  | placeholder |
| `landing_zone.policy.assignments[].enforce` | boolean, default `true` | operator; default | terraform |  |  | placeholder |
| `landing_zone.policy.assignments[].non_compliance_message` | string | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].name` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].resource_group` | string (resource_group), required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].policy_definition_id` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].display_name` | string, required | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].description` | string | operator | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].enforce` | boolean, default `true` | operator; default | terraform |  |  | placeholder |
| `landing_zone.policy.resource_group_assignments[].non_compliance_message` | string | operator | terraform |  |  | placeholder |
| `landing_zone.networks[].name` | string, required | operator | cicd_infra; terraform; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].subscription` | string | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].resource_group` | string (resource_group) | operator | cicd_infra; terraform; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].location` | string (azure_region) | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].role` | string, one of `hub`, `spoke` | operator | cicd_infra; trailwright |  |  | placeholder |
| `landing_zone.networks[].address_space` | array, required | operator | cicd_infra; terraform; trailwright |  |  | placeholder |
| `landing_zone.networks[].dns_servers` | array | operator | cicd_infra; terraform |  |  | placeholder |
| `landing_zone.networks[].subnets[].name` | string, required | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].subnets[].prefix` | string (cidr), required | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].subnets[].network_security_group` | string | operator | cicd_infra; terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].subnets[].route_table` | string | operator | cicd_infra | toolkit-legacy-scripts |  | read |
| `landing_zone.networks[].peer_with` | array | operator |  |  |  | placeholder |
| `landing_zone.networks[].allow_forwarded_traffic` | boolean, default `true` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `landing_zone.networks[].allow_gateway_transit` | boolean, default `false` | operator; default | cicd_infra; terraform | cicd-infra |  | read |
| `landing_zone.networks[].use_remote_gateways` | boolean, default `false` | operator; default | cicd_infra |  |  | placeholder |
| `landing_zone.network_security_groups[].name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].priority` | integer, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].direction` | string, required, one of `Inbound`, `Outbound` | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].access` | string, required, one of `Allow`, `Deny` | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].protocol` | string, default `*`, one of `*`, `Tcp`, `Udp`, `Icmp`, `Esp`, `Ah` | operator; default | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].source_address_prefixes` | array | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].source_port_ranges` | array | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].destination_address_prefixes` | array | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].destination_port_ranges` | array, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.network_security_groups[].rules[].description` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.resource_group` | string (resource_group) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.network` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.sku` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.public_ip_name` | string | operator | terraform |  |  | placeholder |
| `landing_zone.connectivity.vpn_gateway.secondary_public_ip_name` | string | operator | terraform |  |  | placeholder |
| `landing_zone.connectivity.vpn_gateway.active_active` | boolean, default `false` | operator; default | terraform |  |  | placeholder |
| `landing_zone.connectivity.vpn_gateway.bgp_asn` | integer | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].connection_name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].local_gateway_name` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].peer_public_ip` | string (ipv4) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].peer_address_prefixes` | array | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].peer_bgp_address` | string (ipv4) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].peer_asn` | integer | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.site_to_site[].shared_key` | string (kv_ref), required | operator; Key Vault ref | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.point_to_site.address_pool` | string (cidr), required | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.point_to_site.authentication` | string, one of `entra_id`, `certificate`, `radius` | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.point_to_site.protocols` | array, one of `OpenVPN`, `IkeV2`, `SSTP` | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate_name` | string | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.vpn_gateway.point_to_site.root_certificate` | string (kv_ref) | operator; Key Vault ref |  | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.bastion.name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.bastion.resource_group` | string (resource_group) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.bastion.sku` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.bastion.network` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.bastion.public_ip_name` | string | operator | terraform |  |  | placeholder |
| `landing_zone.connectivity.nat_gateway.name` | string, required | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.nat_gateway.resource_group` | string (resource_group) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.nat_gateway.network` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.nat_gateway.subnets` | array | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.nat_gateway.idle_timeout_minutes` | integer | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.connectivity.nat_gateway.public_ip_name` | string | operator | terraform |  |  | placeholder |
| `landing_zone.connectivity.nat_gateway.sku` | string, default `Standard`, one of `Standard`, `StandardV2` | operator; default | terraform |  |  | placeholder |
| `landing_zone.connectivity.firewall.name` | string, required | operator |  |  |  | placeholder |
| `landing_zone.connectivity.firewall.resource_group` | string (resource_group) | operator |  |  |  | placeholder |
| `landing_zone.connectivity.firewall.sku` | string | operator |  |  |  | placeholder |
| `landing_zone.connectivity.firewall.private_ip` | string (ipv4) | operator |  |  |  | placeholder |
| `landing_zone.virtual_machines[].name` | string, required | operator | terraform; ansible; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].hostname` | string (netbios_name) | operator | terraform; ansible | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].role` | string, required, one of `domain_controller`, `jumpbox`, `windows_admin_center`, `syslog`, `management`, `other` | operator | terraform; ansible; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].deploy_target` | string, one of `azure`, `azure_local`, `onprem` | operator | terraform; ansible | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].subscription` | string | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].resource_group` | string (resource_group) | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].network` | string | operator |  | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].subnet` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].private_ip` | string (ipv4) | operator | terraform; ansible; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].size` | string | operator | terraform; trailwright | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].os` | string, one of `windows_server_2022`, `windows_server_2025`, `ubuntu_2404` | operator | terraform; ansible | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].admin_username` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].admin_password` | string (kv_ref) | operator; Key Vault ref | terraform | toolkit-legacy-scripts |  | read |
| `landing_zone.virtual_machines[].dc_promotion` | string, one of `new_forest`, `replica` | operator | ansible |  |  | placeholder |
| `landing_zone.virtual_machines[].dsrm_password` | string (kv_ref) | operator; Key Vault ref | ansible |  |  | placeholder |
| `landing_zone.virtual_machines[].os_disk_size_gb` | integer, default `128` | operator; default | terraform |  |  | placeholder |
| `landing_zone.virtual_machines[].os_disk_type` | string, default `Premium_LRS`, one of `Standard_LRS`, `StandardSSD_LRS`, `StandardSSD_ZRS`, `Premium_LRS`, `Premium_ZRS` | operator; default | terraform |  |  | placeholder |
| `landing_zone.virtual_machines[].os_disk_caching` | string, default `ReadWrite`, one of `None`, `ReadOnly`, `ReadWrite` | operator; default | terraform |  |  | placeholder |
| `landing_zone.virtual_machines[].image_version` | string, default `latest` | operator; default | terraform |  |  | placeholder |
| `landing_zone.log_analytics.name` | string, required | operator; Trailwright | trailwright |  |  | placeholder |
| `landing_zone.storage_accounts[].name` | string (storage_account_name), required | operator |  | infrastructure-helpers |  | read |
| `landing_zone.storage_accounts[].resource_group` | string (resource_group) | operator |  | infrastructure-helpers |  | read |
| `landing_zone.storage_accounts[].sku` | string | operator |  | infrastructure-helpers |  | read |
| `landing_zone.storage_accounts[].purpose` | string | operator |  |  |  | placeholder |

### management_vm

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `management_vm.name` | string, required | operator |  |  |  | placeholder |
| `management_vm.resource_group` | string (resource_group) | operator |  |  |  | placeholder |
| `management_vm.size` | string, default `Standard_D4s_v5` | operator; default |  |  |  | placeholder |
| `management_vm.image_sku` | string, default `2025-datacenter-azure-edition` | operator; default |  |  |  | placeholder |
| `management_vm.os_disk_type` | string, default `Premium_LRS`, one of `Premium_LRS`, `StandardSSD_LRS`, `Standard_LRS` | operator; default |  |  |  | placeholder |
| `management_vm.admin_username` | string | operator |  |  |  | placeholder |
| `management_vm.admin_password` | string (kv_ref) | operator; Key Vault ref |  |  |  | placeholder |
| `management_vm.subnet_id` | string | operator |  |  |  | placeholder |
| `management_vm.toolkit_repository` | string | operator |  |  |  | placeholder |
| `management_vm.toolkit_path` | string | operator |  |  |  | placeholder |
| `management_vm.wsl_distribution` | string, default `Ubuntu` | operator; default |  |  |  | placeholder |

### network_devices

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `network_devices[].hostname` | string, required | operator | trailwright | toolkit-legacy-scripts |  | read |
| `network_devices[].type` | string, required, one of `switch`, `firewall`, `router`, `console_server`, `load_balancer`, `wireless_controller` | operator | trailwright; draftsman | toolkit-legacy-scripts |  | read |
| `network_devices[].role` | string, one of `primary`, `secondary`, `standalone` | operator | trailwright | toolkit-legacy-scripts |  | read |
| `network_devices[].vendor` | string | operator | trailwright; draftsman | toolkit-legacy-scripts |  | read |
| `network_devices[].model` | string | operator | trailwright; draftsman |  |  | placeholder |
| `network_devices[].serial_number` | string | operator |  |  |  | placeholder |
| `network_devices[].firmware_version` | string | operator |  |  |  | placeholder |
| `network_devices[].management.ip_address` |  | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].management.vlan_id` | integer | operator |  |  |  | placeholder |
| `network_devices[].management.protocol` | string, one of `ssh`, `https`, `telnet`, `snmp` | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].credentials.username` | string, required | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].credentials.password` | string (kv_ref), required | operator; Key Vault ref |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ha.enabled` | boolean | operator |  |  |  | placeholder |
| `network_devices[].ha.mode` | string | operator |  |  |  | placeholder |
| `network_devices[].ha.domain_id` | integer | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ha.peer_address` | string (ipv4) | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ha.priority` | integer | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ha.system_mac` | string (mac) | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].mtu` | integer | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ports.uplinks` | array | operator |  |  |  | placeholder |
| `network_devices[].ports.node_ports` | array | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ports.peer_link` | array | operator |  | toolkit-legacy-scripts |  | read |
| `network_devices[].ports.native_vlan_id` | integer | operator |  | toolkit-legacy-scripts |  | read |

### networking

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `networking.management.subnet` | string (cidr), required | operator; Trailwright | ztp; os_configuration; deployment; trailwright; ansible; beacon; terraform | arm-deployment; infrastructure-helpers; os-configuration; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM subnetMask; OS Dns; Network; NicNames; RemoteManagement; UnusedAdapters; Gate NW-015 | read |
| `networking.management.gateway` | string (ipv4), required | operator; Trailwright | ztp; os_configuration; deployment; trailwright; ansible; beacon; terraform | arm-deployment; infrastructure-helpers; pre-cluster-verification; ztp | ARM defaultGateway; OS Dns; Network; NicNames; UnusedAdapters; Gate NW-004; NW-015 | read |
| `networking.management.vlan_id` | integer | operator; Trailwright | ztp; os_configuration; trailwright; ansible; beacon; draftsman | infrastructure-helpers; pre-cluster-verification; toolkit-legacy-scripts; ztp | OS Dns; Network; NicNames; UnusedAdapters; Gate NW-013; NW-015 | read |
| `networking.management.dns_servers` | array, required | operator; Trailwright | ztp; os_configuration; deployment; trailwright; ansible; ranger; beacon; terraform | arm-deployment; infrastructure-helpers; pre-cluster-verification; toolkit-legacy-scripts; ztp | ARM dnsServers; OS Dns; Network; NicNames; UnusedAdapters; Gate ND-006; NW-015 | read |
| `networking.management.ip_assignment` | string, default `static`, one of `static`, `dhcp`, `preconfigured` | operator; Trailwright; default | ztp; os_configuration; deployment; trailwright | infrastructure-helpers; ztp | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~Dns | deprecated |
| `networking.management.use_dhcp` | boolean, default `false` | operator; Trailwright; default | os_configuration; deployment; trailwright; ztp | arm-deployment; pre-cluster-verification | ARM useDhcp; OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read |
| `networking.management.site_ip_range.start` | string (ipv4), required | operator | ztp; os_configuration | infrastructure-helpers | OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read |
| `networking.management.site_ip_range.end` | string (ipv4), required | operator | ztp; os_configuration | infrastructure-helpers | OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read |
| `networking.management.provisioning_network` | string, default `dhcp`, one of `dhcp`, `static` | operator; default | ztp; os_configuration; trailwright | infrastructure-helpers; ztp | OS Dns; Network; UnusedAdapters; ~NicNames | read |
| `networking.management.static_method` | string, default `device`, one of `device`, `site` | operator; default | ztp; os_configuration | infrastructure-helpers; ztp | OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read |
| `networking.management.provisioning_dhcp_range.start` | string (ipv4), required | operator | ztp; os_configuration; trailwright | (part: ztp) | OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read-as-part |
| `networking.management.provisioning_dhcp_range.end` | string (ipv4), required | operator | ztp; os_configuration; trailwright | (part: ztp) | OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters | read-as-part |
| `networking.management.infrastructure_pool.start` | string (ipv4), required | operator; Trailwright | os_configuration; deployment; trailwright; beacon; terraform | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM startingIPAddress; OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters; Gate NW-015 | read |
| `networking.management.infrastructure_pool.end` | string (ipv4), required | operator; Trailwright | os_configuration; deployment; trailwright; beacon; terraform | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM endingIPAddress; OS ~Dns; ~Network; ~NicNames; ~UnusedAdapters; Gate NW-015 | read |
| `networking.oob.subnet` | string (cidr) | operator; Trailwright | os_configuration; trailwright | os-configuration; toolkit-legacy-scripts | OS Network; RemoteManagement | read |
| `networking.oob.gateway` | string (ipv4) | operator; Trailwright | trailwright |  |  | placeholder |
| `networking.oob.vlan_id` | integer | operator |  |  |  | placeholder |
| `networking.ntp_servers` | array | operator; Trailwright | os_configuration; deployment; ansible; trailwright; beacon | arm-deployment; os-configuration; pre-cluster-verification | OS Time; Gate ND-005 | read |
| `networking.intents[].name` | string, required | operator | os_configuration; deployment; trailwright; ranger; beacon; draftsman | pre-cluster-verification; toolkit-legacy-scripts | ARM ~intentList; ~networkingPattern; Gate NW-001; NW-002; NW-003; NW-009; NW-010; NW-011; NW-012; NW-013; NW-014 | read |
| `networking.intents[].traffic` | array, required, one of `management`, `compute`, `storage` | operator | os_configuration; deployment; trailwright; ranger; beacon; draftsman | os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM ~intentList; ~networkingPattern; Gate NW-001; NW-002; NW-003; NW-009; NW-010; NW-011; NW-012; NW-013; NW-014 | read |
| `networking.intents[].adapters` | array, required | operator | os_configuration; deployment; trailwright; ranger; beacon | os-configuration; pre-cluster-verification; toolkit-legacy-scripts | ARM ~intentList; ~networkingPattern; Gate NW-001; NW-002; NW-003; NW-009; NW-010; NW-011; NW-012; NW-013; NW-014 | read |
| `networking.intents[].overrides.qos.cluster_priority` | integer, default `7` | operator; default | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.intents[].overrides.qos.smb_priority` | integer, default `3` | operator; default | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.intents[].overrides.qos.smb_bandwidth_percent` | integer, default `50` | operator; default | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.intents[].overrides.adapter.jumbo_packet` | integer, one of `1514`, `4088`, `9014` | operator | os_configuration; deployment; trailwright; draftsman | pre-cluster-verification | ARM ~intentList; ~networkingPattern; Gate NW-001; NW-002; NW-003; NW-009; NW-010; NW-011; NW-012; NW-013; NW-014 | read |
| `networking.intents[].overrides.adapter.network_direct` | boolean | operator | os_configuration; deployment; trailwright | pre-cluster-verification | ARM ~intentList; ~networkingPattern; Gate NW-001; NW-002; NW-003; NW-009; NW-010; NW-011; NW-012; NW-013; NW-014 | read |
| `networking.intents[].overrides.adapter.network_direct_technology` | string, default `roce_v2`, one of `iwarp`, `roce`, `roce_v2` | operator; default | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.intents[].overrides.virtual_switch.enable_iov` | boolean | operator | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.intents[].overrides.virtual_switch.load_balancing_algorithm` | string, one of `dynamic`, `hyper_v_port` | operator | os_configuration; deployment; trailwright | (part: arm-deployment) | ARM ~intentList; ~networkingPattern | read-as-part |
| `networking.storage.auto_ip` | boolean, default `true` | operator; Trailwright; default | os_configuration; deployment; trailwright | arm-deployment; pre-cluster-verification | ARM enableStorageAutoIp; storageNetworkList | read |
| `networking.storage.switchless_links` | string, one of `single`, `dual` | operator; Trailwright | trailwright |  |  | placeholder |
| `networking.storage.tor_switches` | integer | operator; Trailwright | trailwright |  |  | placeholder |
| `networking.storage.layout` | string, one of `dedicated`, `converged` | operator; Trailwright | os_configuration; trailwright |  |  | placeholder |
| `networking.storage.networks[].name` | string, required | operator | os_configuration; deployment; trailwright | arm-deployment; pre-cluster-verification | ARM nodes; storageNetworkList | read |
| `networking.storage.networks[].adapter` | string, required | operator | os_configuration; deployment; trailwright | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM nodes; storageNetworkList | read |
| `networking.storage.networks[].vlan_id` | integer, required | operator | os_configuration; deployment; trailwright; draftsman | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM nodes; storageNetworkList; Gate NW-014 (named) | read |
| `networking.storage.networks[].subnet` | string (cidr) | operator | os_configuration; deployment; trailwright | arm-deployment; pre-cluster-verification | ARM storageNetworkList | read |
| `networking.cluster_network_properties.bandwidth_percentage_smb` | integer, default `50` | operator; default | deployment | arm-deployment | ARM sanNetworkList | read |
| `networking.cluster_network_properties.jumbo_packet` | integer, default `9014` | operator; default | deployment | arm-deployment | ARM sanNetworkList | read |
| `networking.cluster_network_properties.priority_cluster` | integer, default `7` | operator; default | deployment | arm-deployment | ARM sanNetworkList | read |
| `networking.cluster_network_properties.priority_smb` | integer, default `3` | operator; default | deployment | arm-deployment | ARM sanNetworkList | read |
| `networking.cluster_networks[].name` | string, required | operator | os_configuration; deployment; trailwright | arm-deployment | ARM sanNetworkList; OS ~Network; ~RemoteManagement | read |
| `networking.cluster_networks[].adapter` | string, required | operator | os_configuration; deployment; trailwright | arm-deployment | ARM sanNetworkList; OS ~Network; ~RemoteManagement | read |
| `networking.cluster_networks[].vlan_id` | integer, required | operator | os_configuration; deployment; trailwright | arm-deployment | ARM sanNetworkList; OS ~Network; ~RemoteManagement | read |
| `networking.cluster_networks[].subnet` | string (cidr), required | operator | os_configuration; deployment; trailwright | arm-deployment | ARM sanNetworkList; OS ~Network; ~RemoteManagement | read |
| `networking.cluster_networks[].purpose` | string, one of `management`, `oob`, `automation`, `compute`, `storage`, `other` | operator | os_configuration | (part: os-configuration; pre-cluster-verification) | OS ~Network; ~RemoteManagement | read-as-part |
| `networking.vlans[].name` | string, required | operator | os_configuration; trailwright; ranger; draftsman | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.vlans[].id` | integer, required | operator | os_configuration; trailwright; ranger; draftsman | pre-cluster-verification | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.vlans[].subnet` | string (cidr) | operator | os_configuration; trailwright | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.vlans[].purpose` | string | operator | os_configuration; draftsman | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.logical_networks[].name` | string, required | operator | deployment; trailwright | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.logical_networks[].enabled` | boolean, default `true` | operator; default | deployment | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].ip_allocation_method` | string, default `Static`, one of `Static`, `Dynamic` | operator; default | deployment | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].nsg_name` | string | operator | deployment | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].vm_switch_name` | string | operator | deployment | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].purpose` | string, one of `management`, `oob`, `automation`, `compute`, `storage`, `other` | operator | os_configuration; deployment; draftsman | pre-cluster-verification | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.logical_networks[].vlan_id` | integer | operator | deployment; trailwright; draftsman | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.logical_networks[].address_prefix` | string (cidr) | operator | os_configuration; deployment; trailwright | pre-cluster-verification; toolkit-legacy-scripts | OS ~Network; ~RemoteManagement; Gate NW-015 | read |
| `networking.logical_networks[].gateway` | string (ipv4) | operator | deployment; trailwright | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].dns_servers` | array | operator | deployment; trailwright | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].ip_pool.start` | string (ipv4), required | operator | deployment; trailwright | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.logical_networks[].ip_pool.end` | string (ipv4), required | operator | deployment; trailwright | toolkit-legacy-scripts | OS ~Network; ~RemoteManagement | read |
| `networking.network_security_groups[].name` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].name` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].priority` | integer, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].direction` | string, required, one of `Inbound`, `Outbound` | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].access` | string, required, one of `Allow`, `Deny` | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].protocol` | string, default `*`, one of `*`, `Tcp`, `Udp`, `Icmp` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].source_address_prefixes` | array | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].destination_address_prefixes` | array | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].source_port_ranges` | array | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].destination_port_ranges` | array, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.network_security_groups[].rules[].description` | string | operator | deployment | toolkit-legacy-scripts |  | read |
| `networking.outbound.proxy.url` | string, required | operator; Trailwright | os_configuration; trailwright; ansible; ztp; beacon | os-configuration; pre-cluster-verification; ztp | OS ArcRegistration; Gate NW-006 | read |
| `networking.outbound.proxy.bypass` | array | operator; Trailwright | os_configuration; ztp; trailwright; beacon | os-configuration; ztp | OS ArcRegistration | read |
| `networking.outbound.arc_gateway.name` | string, required | operator; Trailwright | os_configuration; trailwright; ansible; terraform | infrastructure-helpers; os-configuration; pre-cluster-verification | OS ArcRegistration | read |
| `networking.outbound.arc_gateway.resource_group` | string (resource_group) | operator | os_configuration; ansible; terraform | infrastructure-helpers; os-configuration; pre-cluster-verification | OS ArcRegistration | read |
| `networking.outbound.private_path.transport` | string, one of `expressroute`, `site_to_site_vpn` | operator; Trailwright | trailwright |  |  | placeholder |
| `networking.outbound.private_path.virtual_network` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `networking.outbound.private_path.workload_subnet` | string | operator | trailwright |  |  | placeholder |
| `networking.outbound.private_path.firewall_subnet` | string | operator | trailwright |  |  | placeholder |
| `networking.outbound.private_path.firewall_private_ip` | string (ipv4) | operator; Trailwright | os_configuration; trailwright; beacon | os-configuration | OS ArcRegistration | read |
| `networking.outbound.private_path.firewall_port` | integer | operator; Trailwright | os_configuration; trailwright; beacon | os-configuration | OS ArcRegistration | read |
| `networking.outbound.private_path.arc_private_link_scope` | boolean | operator | trailwright |  |  | placeholder |
| `networking.outbound.private_path.proxy_bypass` | array | operator | os_configuration; trailwright; beacon | os-configuration | OS ArcRegistration | read |

### nodes

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `nodes[].name` | string (netbios_name), required | operator; Trailwright; Dell/Redfish discovery (proposes) | ztp; os_configuration; deployment; monitoring; discovery; trailwright; ansible; ranger; beacon; loadtools; draftsman; surveyor | arm-deployment; discovery; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM arcNodeResourceIds; nodes; physicalNodesSettings; storageNetworkList; OS Hostname; Network; RemoteManagement; Sonar nodes[].name; Gate ND-001; NW-001; NW-015; SB-005; ST-011 | read |
| `nodes[].management.ip_address` | string (ipv4), required | operator; Trailwright | ztp; os_configuration; deployment; monitoring; trailwright; ansible; ranger; beacon | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | OS Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 | read |
| `nodes[].management.mac_address` | string (mac) | operator; Trailwright; Dell/Redfish discovery (proposes, applies) | ztp; os_configuration; discovery; trailwright | discovery; infrastructure-helpers; ztp | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters | read |
| `nodes[].management.adapter_name` | string | operator | ztp; os_configuration; ansible | infrastructure-helpers; ztp | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters | read |
| `nodes[].network_adapters[].name` | string, required | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; discovery | arm-deployment; infrastructure-helpers; os-configuration; ztp | ARM nodes; OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-001 (named) | read |
| `nodes[].network_adapters[].mac_address` | string (mac) | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; discovery | discovery; infrastructure-helpers; os-configuration; ztp | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-013 (named) | read |
| `nodes[].network_adapters[].slot` | string | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; discovery | infrastructure-helpers; ztp | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | read |
| `nodes[].network_adapters[].port_index` | integer | operator; Dell/Redfish discovery (proposes) | os_configuration; discovery | infrastructure-helpers | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | read |
| `nodes[].network_adapters[].pci_location.bus` | integer | operator | os_configuration; discovery | os-configuration | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].pci_location.device` | integer | operator | os_configuration; discovery | os-configuration | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].pci_location.function` | integer | operator | os_configuration; discovery | os-configuration | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].vendor` | string | operator; Dell/Redfish discovery (proposes) | os_configuration; discovery |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].network_adapters[].os_name_override` | string | operator | os_configuration; deployment; beacon | infrastructure-helpers; os-configuration | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-013 (named) | read |
| `nodes[].network_adapters[].model` | string | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; discovery | ztp | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | read |
| `nodes[].network_adapters[].speed_gbps` | number | operator; Dell/Redfish discovery (proposes) | os_configuration |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].network_adapters[].rdma` | string, one of `none`, `iwarp`, `roce`, `roce_v2` | operator; Dell/Redfish discovery (proposes) | os_configuration | arm-deployment | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | read |
| `nodes[].network_adapters[].roles` | array, required, one of `management`, `compute`, `storage`, `provisioning`, `iscsi:a`, `iscsi:b`, ... (7) | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; monitoring; discovery | arm-deployment; discovery; infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | ARM nodes; OS Dns; Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 | read |
| `nodes[].network_adapters[].ip_assignment` | string, required, one of `static`, `dhcp_reservation`, `dhcp`, `preconfigured`, `none` | operator; Dell/Redfish discovery (proposes) | ztp; os_configuration; monitoring; discovery | infrastructure-helpers; os-configuration; sonar; ztp | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].ip_address` | string (ipv4) | operator | ztp; os_configuration; deployment; monitoring | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | OS Dns; Mpio; Network; NicNames; RemoteManagement; SanVerify; UnusedAdapters; Gate ND-001; NW-001; NW-015; SB-005 | read |
| `nodes[].network_adapters[].prefix_length` | integer | operator | os_configuration | infrastructure-helpers; os-configuration | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].gateway` | string (ipv4) | operator | os_configuration | infrastructure-helpers | OS Dns; Network; NicNames; UnusedAdapters; ~Mpio; ~RemoteManagement; ~SanVerify | read |
| `nodes[].network_adapters[].dns_servers` | array | operator | os_configuration | infrastructure-helpers | OS Dns; Network; NicNames; UnusedAdapters; ~Mpio; ~RemoteManagement; ~SanVerify | read |
| `nodes[].network_adapters[].vlan_id` | integer | operator | ztp; os_configuration | os-configuration; ztp | OS Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement; Gate NW-015 (named) | read |
| `nodes[].network_adapters[].vlan_mode` | string, one of `access`, `tagged` | operator | ztp; os_configuration | infrastructure-helpers; os-configuration; ztp | OS Dns; Mpio; Network; NicNames; SanVerify; UnusedAdapters; ~RemoteManagement | read |
| `nodes[].network_adapters[].allowed_vlans` | array | operator | deployment |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters; Gate NW-015 (named) | placeholder |
| `nodes[].network_adapters[].switch_port.switch` | string | operator | os_configuration |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].network_adapters[].switch_port.port` | string | operator | os_configuration |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].network_adapters[].switch_port.description` | string | operator | os_configuration |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].network_adapters[].notes` | string | operator | os_configuration |  | OS ~Mpio; ~Network; ~NicNames; ~RemoteManagement; ~SanVerify; ~UnusedAdapters | placeholder |
| `nodes[].serial_number` | string | operator; Trailwright; Dell/Redfish discovery (proposes, applies) | ztp; discovery; trailwright; ranger | discovery; infrastructure-helpers; ztp |  | read |
| `nodes[].bmc.ip_address` | string (ipv4) | operator; Trailwright | ztp; discovery; trailwright; ranger | discovery; infrastructure-helpers; toolkit-legacy-scripts; ztp |  | read |
| `nodes[].bmc.mac_address` | string (mac) | operator; Dell/Redfish discovery (proposes, applies) | discovery | infrastructure-helpers |  | read |
| `nodes[].bmc.type` | string, one of `idrac`, `ilo`, `xcc`, `other` | operator; Dell/Redfish discovery (proposes, applies) | discovery; ranger | discovery; infrastructure-helpers |  | read |
| `nodes[].bmc.username` | string | operator | ztp; discovery | discovery; ztp |  | read |
| `nodes[].bmc.password` | string (kv_ref) | operator; Key Vault ref | ztp; discovery | discovery; ztp |  | read |
| `nodes[].rack` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `nodes[].rack_position` | string | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `nodes[].zone` | string | operator; Trailwright | deployment; trailwright | arm-deployment |  | read |
| `nodes[].storage_ips` | array | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; pre-cluster-verification | ARM storageNetworkList | read |
| `nodes[].arc_machine_name` | string | operator; Trailwright | ztp; os_configuration; deployment; monitoring; trailwright; beacon | infrastructure-helpers; sonar; toolkit-legacy-scripts; ztp | OS Network | read |
| `nodes[].arc_resource_name` | string | operator | ztp; os_configuration | infrastructure-helpers; ztp | OS Network | deprecated |
| `nodes[].bios.*` | string | operator | ztp; os_configuration | discovery |  | read |
| `nodes[].bios_during_provisioning.*` | string | operator | ztp; os_configuration | (part: infrastructure-helpers; ztp) |  | read-as-part |
| `nodes[].maintenance_address` | string (ipv4) | operator | ztp; os_configuration | os-configuration; pre-cluster-verification; ztp |  | read |
| `nodes[].san.hbas[].slot` | string, required | operator | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].type` | string, default `fibre_channel`, one of `fibre_channel`, `iscsi_offload` | operator; default | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].bios_attribute` | string | operator | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].bios_disabled_value` | string | operator | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].bios_enabled_value` | string | operator | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].model` | string | operator | ztp; deployment | ztp | OS ~Mpio; ~SanVerify | read |
| `nodes[].san.hbas[].ports[].wwpn` | string (wwpn), required | operator | os_configuration; deployment | os-configuration | OS Mpio; SanVerify; Gate ST-011 (named) | read |
| `nodes[].san.hbas[].ports[].fabric` | string, required | operator | deployment | (part: pre-cluster-verification) | OS ~Mpio; ~SanVerify | read-as-part |
| `nodes[].san.initiator_iqn` | string (iscsi_name) | operator | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; OS Mpio; SanVerify | read |

### operations

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `operations.monitoring.enabled` | boolean, required | operator; Trailwright | trailwright; ansible | toolkit-legacy-scripts |  | read |
| `operations.monitoring.log_analytics_workspace` | string | operator; Trailwright | trailwright; terraform | toolkit-legacy-scripts |  | read |
| `operations.monitoring.workspace_resource_group` | string (resource_group) | operator; Trailwright | trailwright; terraform | toolkit-legacy-scripts |  | read |
| `operations.monitoring.retention_days` | integer, default `30` | operator; default | terraform | toolkit-legacy-scripts |  | read |
| `operations.monitoring.data_collection_rule` | string | operator | trailwright | toolkit-legacy-scripts |  | read |
| `operations.monitoring.data_collection_endpoint` | string | operator | trailwright | toolkit-legacy-scripts |  | read |
| `operations.monitoring.action_group` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `operations.monitoring.action_group_enable_if_disabled` | boolean, default `false` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `operations.monitoring.alert_email` | string | operator | trailwright; terraform | toolkit-legacy-scripts |  | read |
| `operations.update_method` | string, one of `portal`, `powershell` | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.updates.install_after_deployment` | boolean, default `false` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `operations.updates.target_version` | string, default `latest` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `operations.backup.enabled` | boolean, required | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.backup.approach` | string, one of `host`, `guest`, `both` | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.backup.solution` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.backup.recovery_vault` | string | operator |  |  |  | placeholder |
| `operations.backup.resource_group` | string (resource_group) | operator |  |  |  | placeholder |
| `operations.backup.policy` | string | operator |  |  |  | placeholder |
| `operations.disaster_recovery.method` | string, one of `none`, `asr`, `hyper_v_replica` | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.disaster_recovery.recovery_vault` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.disaster_recovery.resource_group` | string (resource_group) | operator |  |  |  | placeholder |
| `operations.disaster_recovery.replication_policy` | string | operator |  |  |  | placeholder |
| `operations.disaster_recovery.recovery_plan` | string | operator |  |  |  | placeholder |
| `operations.disaster_recovery.network` | string | operator |  |  |  | placeholder |
| `operations.disaster_recovery.test_network` | string | operator |  |  |  | placeholder |
| `operations.disaster_recovery.storage_account` | string (storage_account_name) | operator |  |  |  | placeholder |
| `operations.disaster_recovery.target_rto_minutes` | integer | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.disaster_recovery.target_rpo_minutes` | integer | operator; Trailwright | trailwright |  |  | placeholder |
| `operations.notifications.emails` | array | operator; Trailwright | terraform; trailwright | toolkit-legacy-scripts |  | read |
| `operations.licensing.azure_hybrid_benefit` | boolean | operator; Trailwright | trailwright | toolkit-legacy-scripts |  | read |
| `operations.licensing.windows_server_subscription` | boolean | operator |  | toolkit-legacy-scripts |  | read |
| `operations.licensing.azure_verification_for_vms` | boolean | operator |  |  |  | placeholder |
| `operations.security_logging.enabled` | boolean, default `false` | operator; default |  | toolkit-legacy-scripts |  | read |
| `operations.security_logging.data_collection_rule` | string | operator |  | toolkit-legacy-scripts |  | read |
| `operations.security_logging.security_audit` | string, default `success_and_failure`, one of `success_and_failure`, `failure` | operator; default |  | toolkit-legacy-scripts |  | read |
| `operations.security_logging.event_levels` | array, default `[critical, error, warning]`, one of `critical`, `error`, `warning`, `information`, `verbose` | operator; default |  | toolkit-legacy-scripts |  | read |
| `operations.post_cluster.enabled` | boolean, default `true` | operator; default |  | toolkit-legacy-scripts |  | read |
| `operations.post_cluster.skip_steps` | array, one of `sdn`, `sdn-test`, `quorum`, `security-groups`, `ssh`, `storage-volumes`, ... (15) | operator |  | toolkit-legacy-scripts |  | read |
| `operations.post_cluster.allow_node_restarts` | boolean, default `false` | operator; default |  | toolkit-legacy-scripts |  | read |

### os_configuration

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `os_configuration.clear_storage` | boolean, default `false` | operator; default | os_configuration | os-configuration | OS ClearStorage; Gate ST-002 (named) | read |
| `os_configuration.network.confirm_minutes` | integer, default `10` | operator; default | os_configuration | os-configuration |  | read |
| `os_configuration.network.stable_seconds` | integer, default `60` | operator; default | os_configuration | os-configuration |  | read |
| `os_configuration.remoting.transport` | string, default `winrm`, one of `winrm`, `winrm_https`, `arc` | operator; default | os_configuration; ansible |  | OS ~RemoteManagement | placeholder |
| `os_configuration.remoting.bootstrap_transport` | string, default `none`, one of `none`, `arc`, `smb`, `auto` | operator; default | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.allowed_source_cidrs` | array | operator | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.allow_any_source` | boolean | operator | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.trusted_hosts` | string, default `auto`, one of `auto`, `exact`, `wildcard` | operator; default | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.use_https` | default `auto`, one of `auto`, `True`, `False` | operator; default | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.isolation_confirmed` | boolean | operator | os_configuration | os-configuration | OS RemoteManagement | read |
| `os_configuration.remoting.certificate` | string | operator | os_configuration | os-configuration | OS RemoteManagement | read |

### provisioning

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `provisioning.os_version` | string, required, default `latest` | operator; Trailwright; default | ztp; os_configuration; trailwright | os-configuration; pre-cluster-verification; ztp | Gate ND-004; SB-006 (named) | read |
| `provisioning.iso.image_source` | string, one of `microsoft`, `oem` | operator; Trailwright | trailwright |  |  | placeholder |
| `provisioning.iso.image_uri` | string | operator |  | toolkit-legacy-scripts |  | read |
| `provisioning.simplified.site_name` | string, required | operator; Trailwright | ztp; monitoring; trailwright; beacon | infrastructure-helpers; sonar; ztp |  | read |
| `provisioning.simplified.subscription_id` | string (guid) | operator | ztp; deployment | toolkit-legacy-scripts; ztp |  | read |
| `provisioning.simplified.resource_group` | string (resource_group) | operator | ztp; trailwright; deployment | toolkit-legacy-scripts; ztp |  | read |
| `provisioning.simplified.maintenance_iso` | string, required | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.admin.username` | string, required | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.admin.password` | string (kv_ref), required | operator; Trailwright; Key Vault ref | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.maintenance_password` | string (kv_ref) | operator; Key Vault ref | ztp | ztp |  | read |
| `provisioning.simplified.media_share.name` | string, required | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.media_share.host` | string (ipv4) | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.media_share.host_adapter` | string | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `provisioning.simplified.media_share.account_name` | string, default `svc-ztp-media` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.media_share.keep` | boolean, default `false` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.media_path` | string | operator | ztp | ztp |  | read |
| `provisioning.simplified.evidence_path` | string | operator | ztp; monitoring; beacon | infrastructure-helpers; sonar; ztp | Sonar discoveryPath (file discovery); osConfigEventsPath (file os-configuration-events.jsonl); ztpEvents.path (file ztp-events.jsonl) | read |
| `provisioning.simplified.isolate_san_adapters` | boolean | operator | ztp | ztp |  | read |
| `provisioning.simplified.enable_embedded_nics` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.create_resource_group` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.configuration_name` | string, default `default` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.managed_resource_group_name` | string | operator | ztp; deployment | toolkit-legacy-scripts; ztp |  | read |
| `provisioning.simplified.apply_site_settings` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.use_key_vault_configuration` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.assign_provisioning_roles` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.assign_hci_rp_role` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.network_kind` | string, default `LAN`, one of `LAN`, `WLAN` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.ntp.configuration` | string, default `Automatic`, one of `Automatic`, `Manual` | operator; default | ztp; trailwright | (part: ztp) |  | read-as-part |
| `provisioning.simplified.ntp.server` | string | operator | ztp; trailwright | (part: ztp) |  | read-as-part |
| `provisioning.simplified.ntp.alternate_server` | string | operator | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.site_mode` | string, default `Auto`, one of `Auto`, `Create`, `Reuse` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.deployment_name` | string | operator | ztp; deployment | ztp |  | read |
| `provisioning.simplified.skip_azure_check` | boolean, default `false` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.include_preview` | boolean, default `false` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.max_train` | string | operator | ztp | ztp |  | read |
| `provisioning.simplified.retry_provision_os` | boolean, default `true` | operator; default | ztp | ztp |  | read |
| `provisioning.simplified.usb_image.size_gb` | integer, default `4` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.usb_image.name_prefix` | string, default `ztp-usb-` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.maintenance_environment.port` | integer, default `20001` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.maintenance_environment.username` | string, default `edgeuser` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.bootstrap_minutes` | integer, default `120` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.bootstrap_voucher_minutes` | integer, default `90` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.bootstrap_stall_minutes` | integer, default `20` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.voucher_wait_minutes` | integer, default `120` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.device_minutes` | integer, default `30` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.ready_minutes` | integer, default `180` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.network_minutes` | integer, default `60` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.restore_settle_minutes` | integer, default `5` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.bios_minutes` | integer, default `30` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.adapters_minutes` | integer, default `10` | operator; default | ztp | (part: ztp) |  | read-as-part |
| `provisioning.simplified.timeouts.poll_interval_seconds` | integer, default `60` | operator; default | ztp | (part: ztp) |  | read-as-part |

### scenario

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `scenario.identity` | string, one of `active_directory`, `local_identity` | operator; Trailwright | os_configuration; deployment; monitoring; trailwright; ranger; beacon; ansible; terraform | arm-deployment; discovery; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts | OS DomainJoin; Sonar identityModel; Gate RD-006 | read |
| `scenario.storage_architecture` | string, default `s2d`, one of `s2d`, `san`, `hybrid` | operator; Trailwright; default | os_configuration; deployment; trailwright; ansible; terraform | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS ClearStorage; Mpio; SanVerify; Gate NW-013; ST-004; ST-008 | read |
| `scenario.storage_connectivity` | string, default `switched`, one of `switched`, `switchless` | operator; Trailwright; default | deployment; trailwright; draftsman; terraform | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | ARM networkingType; storageConnectivitySwitchless | read |
| `scenario.topology` | string, one of `standard`, `rack_aware` | operator; Trailwright | deployment; trailwright; draftsman; surveyor | arm-deployment; toolkit-legacy-scripts |  | read |
| `scenario.connectivity` | string, one of `connected`, `disconnected` | operator; Trailwright | deployment; trailwright | arm-deployment; pre-cluster-verification; toolkit-legacy-scripts | Gate NW-005 | read |
| `scenario.cloud` | string, one of `public`, `government` | operator; Trailwright | os_configuration; deployment; trailwright; ansible; beacon | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS ArcRegistration; Gate NW-005 | read |
| `scenario.outbound_path` | string, one of `direct`, `proxy`, `arc_gateway`, `proxy_arc_gateway`, `private_path` | operator; Trailwright | os_configuration; trailwright; ansible; ztp; beacon | infrastructure-helpers; os-configuration; pre-cluster-verification; ztp | OS ArcRegistration; Gate NW-006 | read |
| `scenario.os_install` | string, one of `iso`, `simplified` | operator; Trailwright | ztp; os_configuration; monitoring; trailwright; ansible; terraform | infrastructure-helpers; os-configuration; pre-cluster-verification; sonar; toolkit-legacy-scripts; ztp | Sonar provisioningRoute | read |
| `scenario.deploy_method` | string, one of `portal`, `arm` | operator; Trailwright | trailwright |  |  | placeholder |
| `scenario.environment_class` | string, default `production`, one of `lab`, `test`, `dev`, `production`, `dmz` | operator; default | os_configuration; terraform | os-configuration; toolkit-legacy-scripts | OS DomainJoin; RemoteManagement | read |

### sdn

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `sdn.enabled` | boolean, required | operator; Trailwright | deployment; trailwright; ranger | toolkit-legacy-scripts |  | read |
| `sdn.prefix` | string | operator | deployment; trailwright; ranger | toolkit-legacy-scripts |  | read |
| `sdn.dns_records` | string, one of `dynamic`, `static` | operator | deployment; trailwright | toolkit-legacy-scripts |  | read |
| `sdn.acknowledge_maintenance_window` | boolean, default `false` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `sdn.acknowledge_dns_record` | boolean, default `false` | operator; default | deployment | toolkit-legacy-scripts |  | read |

### secrets

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `secrets.provider` | string, default `keyvault`, one of `keyvault`, `env`, `file`, `command` | operator; default | os_configuration; deployment; discovery; cicd_infra | toolkit-legacy-scripts |  | read |
| `secrets.file.directory` | string | operator | ztp; os_configuration; deployment; discovery; cicd_infra | toolkit-legacy-scripts |  | read |
| `secrets.command.executable` | string | operator | ztp; os_configuration; deployment; discovery; cicd_infra | toolkit-legacy-scripts |  | read |
| `secrets.command.arguments` | array | operator | ztp; os_configuration; deployment; discovery; cicd_infra | toolkit-legacy-scripts |  | read |
| `secrets.command.timeout_seconds` | integer, default `30` | operator; default | ztp; os_configuration; deployment; discovery; cicd_infra | toolkit-legacy-scripts |  | read |

### security

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `security.level` | string, default `recommended`, one of `recommended`, `customized` | operator; Trailwright; default | deployment; trailwright | arm-deployment | ARM securityLevel | read |
| `security.drift_control` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM driftControlEnforced | read |
| `security.credential_guard` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM credentialGuardEnforced | read |
| `security.smb_signing` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM smbSigningEnforced | read |
| `security.smb_cluster_encryption` | boolean, default `false` | operator; default | deployment; trailwright | arm-deployment | ARM smbClusterEncryption | read |
| `security.bitlocker_boot_volume` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM bitlockerBootVolume | read |
| `security.bitlocker_data_volumes` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM bitlockerDataVolumes | read |
| `security.wdac` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment | ARM wdacEnforced | read |
| `security.baseline_settings[].type` | string, required, one of `SecuritySettings`, `SecuredCore`, `DefenderAntivirus` | operator |  | toolkit-legacy-scripts |  | read |
| `security.baseline_settings[].name` | string, required | operator |  | toolkit-legacy-scripts |  | read |
| `security.baseline_settings[].value` | required | operator |  | toolkit-legacy-scripts |  | read |
| `security.baseline_settings[].acknowledge_weaker_security` | boolean, default `false` | operator; default |  | toolkit-legacy-scripts |  | read |
| `security.defender_for_cloud.enabled` | boolean, default `true` | operator; default |  | toolkit-legacy-scripts |  | read |
| `security.defender_for_cloud.apply_cloud_security_benchmark` | boolean, default `true` | operator; default |  | toolkit-legacy-scripts |  | read |
| `security.defender_for_cloud.security_contact_email` | string | operator | terraform | toolkit-legacy-scripts |  | read |
| `security.defender_for_cloud.alert_notifications` | boolean, default `true` | operator; default | terraform |  |  | placeholder |
| `security.defender_for_cloud.alerts_to_admins` | boolean, default `true` | operator; default | terraform |  |  | placeholder |
| `security.telemetry.streaming_data` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment; toolkit-legacy-scripts | ARM streamingDataClient | read |
| `security.telemetry.episodic_data_upload` | boolean, default `true` | operator; default | deployment; trailwright | arm-deployment; toolkit-legacy-scripts | ARM episodicDataUpload | read |
| `security.telemetry.eu_location` | boolean, default `false` | operator; default | deployment; trailwright | arm-deployment; toolkit-legacy-scripts | ARM euLocation | read |
| `security.telemetry.diagnostic_level` | string, one of `Off`, `Basic`, `Enhanced` | operator |  | toolkit-legacy-scripts |  | read |

### site

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `site.code` | string, required | operator; Trailwright | ztp; trailwright; terraform | ztp |  | read |
| `site.location` | string | operator; Trailwright | trailwright |  |  | placeholder |
| `site.datacenter` | string | operator |  |  |  | placeholder |
| `site.name` | string | operator; Trailwright | ztp; trailwright | ztp |  | read |
| `site.owner` | string | operator | trailwright |  |  | placeholder |
| `site.customer` | string | operator; Trailwright | trailwright | toolkit-legacy-scripts |  | read |
| `site.time_zone` | string | operator; Trailwright | ztp; os_configuration; trailwright | os-configuration; ztp | OS Time | read |

### storage

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `storage.configuration_mode` | string, default `infra_only`, one of `express`, `infra_only`, `keep_storage` | operator; Trailwright; default | deployment; trailwright; terraform | arm-deployment | ARM configurationMode | read |
| `storage.pool.name` | string | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.pool.thin_provisioning_alert_threshold_percent` | integer | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.csv.read_cache_size_mib` | integer | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].name` | string, required | operator | deployment; trailwright; ranger; loadtools | toolkit-legacy-scripts |  | read |
| `storage.volumes[].size_gib` | number, required | operator | deployment; trailwright; ranger | toolkit-legacy-scripts |  | read |
| `storage.volumes[].resiliency` | string, one of `two_way`, `three_way`, `four_way`, `parity`, `nested_two_way`, `mirror_accelerated_parity`, ... (7) | operator | deployment; trailwright; ranger | toolkit-legacy-scripts |  | read |
| `storage.volumes[].provisioning_type` | string, one of `thin`, `fixed` | operator | deployment; trailwright | toolkit-legacy-scripts |  | read |
| `storage.volumes[].file_system` | string, default `refs`, one of `refs`, `ntfs` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].parity_percent` | integer, default `80` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].media_type` | string, one of `ssd`, `hdd` | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].deduplication.type` | string, default `none`, one of `none`, `dedup`, `compress`, `dedup_and_compress` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].deduplication.schedule.start_time` | string | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].deduplication.schedule.days` | array, one of `Sunday`, `Monday`, `Tuesday`, `Wednesday`, `Thursday`, `Friday`, ... (8) | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.volumes[].deduplication.schedule.duration_hours` | integer | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.paths[].name` | string, required | operator | deployment; loadtools | toolkit-legacy-scripts |  | read |
| `storage.paths[].path` | string, required | operator | deployment; loadtools | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].name` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].os_type` | string, required, one of `Windows`, `Linux` | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].publisher` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].offer` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].sku` | string, required | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].version` | string, default `latest` | operator; default | deployment | toolkit-legacy-scripts |  | read |
| `storage.vm_images[].storage_path` | string | operator | deployment | toolkit-legacy-scripts |  | read |
| `storage.san.type` | string, required, one of `fibre_channel`, `iscsi` | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS Mpio; SanVerify; Gate ST-011 | read |
| `storage.san.array.name` | string, required | operator |  |  | OS ~Mpio; ~SanVerify | placeholder |
| `storage.san.array.vendor` | string, required | operator | os_configuration; deployment | os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS Mpio; SanVerify; Gate ST-004; ST-006; ST-007 | read |
| `storage.san.array.model` | string, required | operator | os_configuration; deployment | os-configuration; pre-cluster-verification; toolkit-legacy-scripts | OS Mpio; SanVerify; Gate ST-004; ST-006; ST-007 | read |
| `storage.san.array.management_address` | string (ipv4) | operator |  |  | OS ~Mpio; ~SanVerify | placeholder |
| `storage.san.fibre_channel.fabrics[].name` | string, required | operator | deployment |  | OS ~Mpio; ~SanVerify | validated-only |
| `storage.san.fibre_channel.fabrics[].switch` | string | operator |  |  | OS ~Mpio; ~SanVerify | placeholder |
| `storage.san.fibre_channel.fabrics[].zone_set` | string | operator |  |  | OS ~Mpio; ~SanVerify | placeholder |
| `storage.san.fibre_channel.target_wwpns[].wwpn` | string (wwpn), required | operator | deployment |  | OS ~Mpio; ~SanVerify | validated-only |
| `storage.san.fibre_channel.target_wwpns[].fabric` | string, required | operator | deployment |  | OS ~Mpio; ~SanVerify | validated-only |
| `storage.san.iscsi.targets[].iqn` | string (iscsi_name), required | operator | os_configuration; deployment | os-configuration | OS Mpio; SanVerify | read |
| `storage.san.iscsi.targets[].portals` | array, required | operator | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; OS Mpio; SanVerify | read |
| `storage.san.iscsi.targets[].fabric` | string | operator | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; OS Mpio; SanVerify | read |
| `storage.san.iscsi.chap.enabled` | boolean, required, default `false` | operator; default | os_configuration; deployment | arm-deployment; os-configuration | ARM chapType; OS Mpio; SanVerify | read |
| `storage.san.iscsi.chap.username` | string | operator | deployment | arm-deployment | ARM chapUsername; OS ~Mpio; ~SanVerify | read |
| `storage.san.iscsi.chap.secret` | string (kv_ref) | operator; Key Vault ref | deployment | arm-deployment | ARM chapCredential; OS ~Mpio; ~SanVerify | read |
| `storage.san.iscsi.chap.mutual` | boolean, default `false` | operator; default | deployment | arm-deployment | ARM chapType; OS ~Mpio; ~SanVerify | read |
| `storage.san.iscsi.jumbo_packet` | integer, default `1514` | operator; default | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; OS Mpio; SanVerify | read |
| `storage.san.iscsi.qos.enabled` | boolean, default `false` | operator; default | os_configuration | os-configuration | OS Mpio; SanVerify | read |
| `storage.san.iscsi.qos.priority` | integer, default `4` | operator; default | os_configuration | os-configuration | OS Mpio; SanVerify | read |
| `storage.san.iscsi.networks[].fabric` | string, required, one of `A`, `B` | operator | os_configuration; deployment | arm-deployment; os-configuration | OS Mpio; SanVerify | read |
| `storage.san.iscsi.networks[].vlan_id` | integer, default `0` | operator; default | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; storageNetworkList; OS Mpio; SanVerify | read |
| `storage.san.iscsi.networks[].subnet` | string, required | operator | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; storageNetworkList; OS Mpio; SanVerify | read |
| `storage.san.iscsi.networks[].next_hop` | string | operator | os_configuration; deployment | arm-deployment; os-configuration | ARM nodes; OS Mpio; SanVerify | read |
| `storage.san.infra_volume_lun_id` | string | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; os-configuration; toolkit-legacy-scripts | ARM infraVolLunId; OS Mpio; SanVerify | read |
| `storage.san.performance_history_lun_id` | string | operator; Trailwright | os_configuration; deployment; trailwright | arm-deployment; os-configuration; toolkit-legacy-scripts | ARM infraPerfLunId; OS Mpio; SanVerify | read |
| `storage.san.luns[].name` | string, required | operator | deployment; trailwright | os-configuration; toolkit-legacy-scripts | OS ~Mpio; ~SanVerify | read |
| `storage.san.luns[].unique_id` | string | operator | deployment | os-configuration; toolkit-legacy-scripts | OS ~Mpio; ~SanVerify | read |
| `storage.san.luns[].size_gib` | number, required | operator | deployment; trailwright | toolkit-legacy-scripts | OS ~Mpio; ~SanVerify | read |
| `storage.san.luns[].lun_id` | string | operator | deployment | os-configuration; toolkit-legacy-scripts | OS ~Mpio; ~SanVerify | read |

### tags

| Path | Type, default, allowed | Provided by | Tools | Read by | Becomes | Status |
| --- | --- | --- | --- | --- | --- | --- |
| `tags.*` | string | operator | ztp; cicd_infra; terraform; trailwright | toolkit-legacy-scripts |  | read |

## Variables owned by a tool

The registry lists the variables of each tool under `tools.<tool>.<kind>.<group>.<name>`: command parameters, settings, config keys, events, state and handoff fields, secret names, environment variables. Each row in the CSV says where the tool reads or writes it (`readers`). The kinds:

| Tool | Kind | Variables | read | placeholder |
| --- | --- | ---: | ---: | ---: |
| ansible | config_keys | 13 | 13 | 0 |
| ansible | variables | 119 | 119 | 0 |
| arm_deployment | config_keys | 26 | 26 | 0 |
| arm_deployment | env_vars | 3 | 3 | 0 |
| arm_deployment | event_fields | 18 | 18 | 0 |
| arm_deployment | parameters | 1124 | 1124 | 0 |
| arm_deployment | report_fields | 19 | 19 | 0 |
| arm_deployment | run_settings | 41 | 41 | 0 |
| arm_deployment | secret_names | 2 | 2 | 0 |
| beacon | config_keys | 30 | 30 | 0 |
| beacon | parameters | 52 | 52 | 0 |
| cicd_infra | ansible_variables | 28 | 28 | 0 |
| cicd_infra | env_vars | 169 | 169 | 0 |
| cicd_infra | parameters | 31 | 31 | 0 |
| cicd_infra | pipeline_inputs | 419 | 419 | 0 |
| cicd_infra | pipeline_variables | 209 | 209 | 0 |
| cicd_infra | secret_names | 27 | 27 | 0 |
| cicd_infra | terraform_variables | 121 | 121 | 0 |
| discovery | config_keys | 77 | 77 | 0 |
| discovery | parameters | 73 | 73 | 0 |
| discovery | secret_names | 2 | 2 | 0 |
| draftsman | env_vars | 1 | 1 | 0 |
| draftsman | url_parameters | 6 | 6 | 0 |
| loadtools | ansible_variables | 10 | 10 | 0 |
| loadtools | config_keys | 287 | 94 | 193 |
| loadtools | env_vars | 4 | 4 | 0 |
| loadtools | parameters | 293 | 293 | 0 |
| loadtools | pipeline_inputs | 6 | 6 | 0 |
| os_configuration | config_keys | 83 | 83 | 0 |
| os_configuration | env_vars | 1 | 1 | 0 |
| os_configuration | event_fields | 83 | 83 | 0 |
| os_configuration | guard_settings | 27 | 27 | 0 |
| os_configuration | parameters | 49 | 49 | 0 |
| os_configuration | run_settings | 30 | 30 | 0 |
| os_configuration | secret_names | 10 | 10 | 0 |
| ranger | config_keys | 97 | 95 | 2 |
| ranger | env_vars | 2 | 2 | 0 |
| ranger | parameters | 116 | 116 | 0 |
| s2d_cartographer | config_keys | 29 | 29 | 0 |
| s2d_cartographer | parameters | 67 | 67 | 0 |
| sonar | config_keys | 62 | 62 | 0 |
| sonar | env_vars | 3 | 3 | 0 |
| sonar | event_fields | 114 | 114 | 0 |
| sonar | parameters | 72 | 72 | 0 |
| sonar | secret_names | 9 | 9 | 0 |
| sonar | state_fields | 8 | 8 | 0 |
| surveyor | handoff_fields | 17 | 17 | 0 |
| terraform | variables | 427 | 427 | 0 |
| trailwright | parameters | 3 | 3 | 0 |
| ztp | config_keys | 134 | 126 | 8 |
| ztp | env_vars | 10 | 10 | 0 |
| ztp | handoff_fields | 39 | 39 | 0 |
| ztp | parameters | 621 | 621 | 0 |
| ztp | secret_names | 10 | 10 | 0 |
| ztp | state_fields | 30 | 30 | 0 |

## How the scan works, and what it cannot see

The scan parses PowerShell with the language parser (nothing is run) and records a key when code reads it in one of three ways: `chain` (`$infra.cluster.name`, `$node['bmc']['ip_address']`, the item of a `foreach` over `$infra.nodes`, `$_` in `Where-Object`), `literal` (a string that is exactly a registry path, or `Get-AzlProp $node 'bmc.ip_address'`, `.Contains('x')`, or `Get-Field $item 'name'` where the same script defines Get-Field as a function that reads one key of a map and $item is an item of a list the script got from the file with `Get-AzlInfrastructureValue`), or `inferred` (a prefix plus a literal key in the same loop). The Trailwright catalog and Sonar's documented key mapping are read as text.

What it cannot see: a key read by a path built at run time from data; a value passed to another function that reads it there under another name (the map follows only functions that read the key by name; the ARM and OS tables follow one helper level); code that is not PowerShell (the Ansible roles, the Trailwright exporters, which still write the schema 4 shape); the tools' own feeds read by other tools (for example Sonar reading ZTP events). A variable shown as placeholder or read as part may still be used in one of those ways.

