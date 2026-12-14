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

## Official modules

| Task | Module (collection, version) | Documentation |
| --- | --- | --- |
| Azure Monitor Agent extension of each Arc machine | `azure.azcollection.azure_rm_arcmachineextensions` (azure.azcollection 4.3.0) | <https://docs.ansible.com/projects/ansible/latest/collections/azure/azcollection/azure_rm_arcmachineextensions_module.html> |

The task runs on the controller (`delegate_to: localhost`) against the Arc machine resource `inventory_hostname_short` in `cluster_resource_group`; the node needs no Az module and no Azure sign-in. The controller signs in without a client secret: `az login` with a federated credential, or the OIDC variables `AZURE_CLIENT_ID`, `AZURE_TENANT` and `AZURE_FEDERATED_TOKEN_FILE` (the module's `oidc_token_file_path`). The role stops when `AZURE_SECRET` is set on the controller. Install the Python requirements of azure.azcollection on the controller (the roles that read Key Vault secrets need them too).

`azure_rm_monitordatacollectionrules` is not used: this role creates no data collection rule (the portal creates the one Insights uses), so there is nothing for the module to manage. The Azure Local Insights task stays a note.
