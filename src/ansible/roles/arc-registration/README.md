# Role: arc-registration

Registers each Azure Local node with Azure Arc: endpoint check, Arc initialization (`Invoke-AzStackHciArcInitialization`), validation. Used by `src/ansible/playbooks/03-arc-registration.yml`; the matching scripts are in `scripts/deploy/04-cluster-deployment/phase-04-arc-registration/`.

## Sign-in: federated credential, no client secret

The role holds and takes **no client secret**. The deployment identity is a user or a service principal; a federated credential (OIDC) first, a certificate second. The Ansible **controller** must already be signed in to Azure with that identity before the play runs:

| Where | How the controller signs in |
| --- | --- |
| GitHub Actions | `azure/login` with the OIDC federated credential (it runs `az login`) |
| Azure DevOps | `AzureCLI@2` with a workload identity federation service connection |
| GitLab CI | the `id_token`, then `az login --service-principal --federated-token "$TOKEN"` |
| Standalone, from a VM | `az login --service-principal --certificate`, or `az login` as the deployment user (`az cloud set` first when the cloud is not the public one) |

What the role does:

1. Checks the sign-in on the controller (`az account show`, read only, also in `--check`). A real run stops with a message when there is no sign-in, when it is in another tenant or cloud than `azure_tenant_id` and `azure_cloud`, or when `AZURE_CLIENT_SECRET` is set.
2. For each node, just before that node registers, takes a **fresh** ARM access token from the sign-in (`az account get-access-token --resource <resource manager endpoint>`; Azure CLI tokens live at least 5 and at most 60 minutes).
3. Passes the token to the node as a parameter of one task with `no_log: true` and runs `Invoke-AzStackHciArcInitialization -ArmAccessToken` (the parameter Learn documents; the node needs no Az module and no sign-in). `AccountID` is `spn_client_id` or, when that is empty, the name of the signed-in identity.

The token is never in a file, a variable of the inventory, a fact or the log. If a registration outlasts the token (an update and a reboot, 40 to 45 minutes) or fails with 401, run the playbook again: Learn says to rerun with a new token.

`--check`: the role only reports whether the controller is signed in; nothing is registered.

Roles needed by the identity on the resource group: Azure Connected Machine Onboarding and Azure Connected Machine Resource Administrator (Learn, Assign required permissions for Azure Local deployment). The Arc gateway needs no more for the registration.

## Variables

| Variable | Source |
| --- | --- |
| `azure_tenant_id`, `azure_subscription_azure_local`, `azure_location`, `cluster_resource_group`, `azure_cloud`, `azure_cloud_endpoints` | group_vars written from `infrastructure.yml` |
| `spn_client_id` | group_vars; optional; passed as `AccountID` (default: the signed-in identity) |
| `arc_proxy`, `arc_gateway_id`, `arc_registration_timeout` | `defaults/main.yml` (empty means not used) |

Controller requirement: Azure CLI (`az`) on the Ansible controller.

## Not run live

This route was written from Learn and checked offline only (syntax, lint, tests). It has not been run against a node.
