# Role: monitoring-agents

Installs the Azure Monitor Agent extension on each Azure Local node (Part 5, Phase 2) and notes the Azure Local Insights step. It creates no data collection rule: the rule Insights uses is the one the portal creates. Run by `playbooks/04-monitoring-setup.yml` on `cluster_nodes`. Part 5 is outside the on-premises readiness and deployment tasks of Parts 3 and 4; the PowerShell route is `scripts/deploy/05-operational-foundations/phase-02-monitoring-observability/`.

## Variables

| Variable | Source | Default |
| --- | --- | --- |
| `azure_subscription_azure_local`, `cluster_resource_group`, `cluster_name`, `hci_insights_enabled` | `inventory/group_vars/all.yml`, generated | none (required) |
| `ama_enable_automatic_upgrade` | `defaults/main.yml` | `true` |

## Example

```bash
ansible-playbook -i inventory/hosts.yml playbooks/04-monitoring-setup.yml --check --diff
```

Tags: `monitoring`, `operational-foundations` (set by the playbook).
