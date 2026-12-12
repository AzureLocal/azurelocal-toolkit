# Enable Remote Desktop on Azure Local nodes with Azure Policy

Azure Local turns Remote Desktop (RDP) off when the deployment completes, for security. This policy gives you one place in Azure to say "the nodes in this scope should have Remote Desktop enabled" and have Azure do it. Use it only when you need RDP on the nodes (for example during bring-up), and set the effect to `Disabled` or remove the assignment when you do not.

| What | Where |
|---|---|
| Policy definition | `config/azure/policy/definitions/enable-rdp-azure-local-nodes.json` |
| Assignment and remediation script | `scripts/common/utilities/tools/New-RdpRemediationPolicy.ps1` |
| Tests | `tests/utilities/RdpRemediationPolicy.Tests.ps1` |

## Why Run Command and not machine configuration

The target is the Arc-enabled machine of each node (`Microsoft.HybridCompute/machines`). Two approaches can change an operating system setting from Azure Policy:

| | Run Command (chosen) | Machine configuration (guest configuration) |
|---|---|---|
| How it works | `deployIfNotExists` deploys a `Microsoft.HybridCompute/machines/runCommands` resource. The Connected Machine agent (1.33 or later) runs the script on the node as SYSTEM. | A custom DSC package is built with the GuestConfiguration module, published to a storage account and referenced by the policy (content URI and hash). The agent audits and, with remediation, applies it. |
| Needs | The Connected Machine agent only. No extension, package or storage. | A build pipeline for the package, a storage account the nodes can reach, the `Microsoft.GuestConfiguration` resource provider, and the machine configuration extension on every node. |
| Sees real state | No. Azure Policy cannot read the Remote Desktop setting. A machine is compliant when it has the Run Command resource of the configured name. | Yes. The package audits the setting, so drift is reported and can be corrected again. |
| Status | Run Command on Arc-enabled servers is in preview. | Generally available for Arc-enabled Windows servers. |

Microsoft's Azure Local documentation enables Remote Desktop from a PowerShell session on the node with `Enable-ASRemoteDesktop`. Run Command does exactly that, from Azure, with no inbound port and no session. Machine configuration would be the better fit if you needed continuous drift correction, but it costs a package pipeline and storage for one setting, and its support on Azure Local host nodes is not documented as a supported scenario (Learn documents it for Arc-enabled servers and for VMs on Azure Local). So the policy uses Run Command. If you later need drift correction, replace the definition with a machine configuration one; the assignment script and remediation flow stay the same.

## How it behaves

- **Scope of the rule:** Arc-enabled machines whose image offer is Windows. Narrow it by where you assign it: assign at the resource group of the nodes (the script's default), not at a subscription that holds other Windows servers.
- **Compliance:** a machine is compliant when a Run Command named by the `runCommandName` parameter (default `Enable-RDP-v1`) exists. The policy cannot tell whether someone turned Remote Desktop off again afterwards.
- **New and changed machines:** remediated by the policy itself shortly after they are created or updated.
- **Existing machines:** they show as non-compliant after the first evaluation (up to about 30 minutes after the assignment). Run the script again with `-StartRemediation`, or create a remediation task in the portal under Policy, Remediation.
- **Run it again on every node:** assign with a new `-RunCommandName` (for example `Enable-RDP-v2`), or delete the Run Command resources, then start a remediation task.
- **The script on the node** reads `fDenyTSConnections`. If Remote Desktop is off it runs `Enable-ASRemoteDesktop` (present on Azure Local), or falls back to setting the registry value and enabling the built-in Remote Desktop firewall rule group. It then checks the value and fails the Run Command if it is still off. Run it twice and nothing changes the second time.

## Remote Desktop stays scoped by the node firewall

The policy turns the Remote Desktop service setting on. It does not open the firewall to everyone and it changes no rule scope: it never edits a rule's remote address, profile or port. Who can reach port 3389 is still decided by the node's Windows Firewall settings (and the network in front of it). If the node firewall limits Remote Desktop to the management network, that limit stays in place.

## Prerequisites

- Connected Machine agent 1.33 or later on every node.
- The `Microsoft.HybridCompute` resource provider (already registered where the nodes are Arc-enabled).
- `Az.Accounts` and `Az.Resources` (and `Az.PolicyInsights` for `-StartRemediation`), PowerShell 7, signed in to the tenant in `azure.tenant_id`.
- To run the script: rights to write policy definitions, policy assignments and role assignments at the scope (Owner, or Resource Policy Contributor plus User Access Administrator).
- The assignment's managed identity gets **Azure Connected Machine Resource Administrator** at the assignment scope, because writing a Run Command needs `Microsoft.HybridCompute/machines/runCommands/write`. The definition lists this role in `roleDefinitionIds` and the script grants it (skip with `-SkipRoleAssignment` if your process grants roles).
- Run Command can be blocked on a node with the agent's extension block list (`azcmagent config set extensions.blocklist`); a node that blocks it cannot be remediated.

## Use

All values come from `infrastructure.yml`: `azure.tenant_id`, `azure.location` (region of the assignment's managed identity), `azure.subscription_id` and `azure.resource_group`.

```powershell
# 1. See what would happen. Nothing is sent to Azure.
./scripts/common/utilities/tools/New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

# 2. Create the definition, assign it on the cluster's resource group, grant the role.
Connect-AzAccount -Tenant <tenant-id>
./scripts/common/utilities/tools/New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml

# 3. After the first compliance evaluation, fix the nodes that already exist.
./scripts/common/utilities/tools/New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml -StartRemediation
```

| Parameter | Meaning |
|---|---|
| `-InfrastructureFile` | The master `infrastructure.yml` (required). |
| `-DefinitionPath` | Another policy definition file (default: the one in `config/azure/policy/definitions`). |
| `-ScopeLevel` | `ResourceGroup` (default, `azure.resource_group`) or `Subscription`. |
| `-RunCommandName` | Overrides the `runCommandName` policy parameter. |
| `-EnforcementMode` | `Default` or `DoNotEnforce` (report only; a remediation task still works). |
| `-StartRemediation` | Also start a remediation task now. |
| `-SkipRoleAssignment` | Do not grant the identity its role. |
| `-LogPath` | Also append the progress lines to a file outside the repository. |

Exit codes: 0 done (or planned under `-WhatIf`); 1 an Azure call or precondition failed; 2 a value in the file or the definition is missing or unusable (nothing was sent).

The script is idempotent: an existing definition is updated, an existing assignment and role assignment are reported and kept.

## Turn it off or remove it

Assign again with the effect `Disabled`, or delete the policy assignment. Removing the policy does not disable Remote Desktop on the nodes and does not delete the Run Command resources; to turn Remote Desktop off again run `Disable-ASRemoteDesktop` on the node, or send a Run Command that does.

## Not verified on hardware

The definition and script were authored and tested with mocked Azure calls only; nothing was assigned in Azure. Before relying on it, assign it with `-ScopeLevel ResourceGroup` on a test resource group with one node and confirm the Run Command succeeds on an Azure Local node (the policy alias `Microsoft.HybridCompute/imageOffer` and the Run Command API version `2025-06-01` are taken from Microsoft's documentation and the built-in guest configuration definitions, and are checked by Azure when the definition is created).

## References

- [Remediate non-compliant resources with Azure Policy](https://learn.microsoft.com/azure/governance/policy/how-to/remediate-resources)
- [Azure Policy deployIfNotExists effect](https://learn.microsoft.com/azure/governance/policy/concepts/effect-deploy-if-not-exists)
- [Run command on Azure Arc-enabled servers](https://learn.microsoft.com/azure/azure-arc/servers/run-command)
- [Deploy Azure Local using the Azure portal: Enable RDP](https://learn.microsoft.com/azure/azure-local/deploy/deploy-via-portal#enable-rdp)
- [What is Azure Machine Configuration?](https://learn.microsoft.com/azure/governance/machine-configuration/overview/01-overview-concepts)
