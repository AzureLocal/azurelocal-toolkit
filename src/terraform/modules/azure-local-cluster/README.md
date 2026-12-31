# azure-local-cluster

Deploys an Azure Local cluster: the witness storage account, the Key Vault and its secrets, the edge devices, the role assignments, the cluster, the validation and the deployment.

The module sends what Microsoft's ARM template sends. The template is [create-cluster](https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster), described on Microsoft Learn in [Deploy Azure Local via Azure Resource Manager deployment template](https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template).

It is made from the Azure Verified Module [avm-res-azurestackhci-cluster](https://github.com/Azure/terraform-azurerm-avm-res-azurestackhci-cluster), release 2.0.2 (MIT, see `LICENSE`). That release takes at most two network intents and no Solution Builder Extension, so the toolkit cannot use it for every design. Return to the registry module when a release takes both.

## What differs from release 2.0.2

| Subject | Here | Release 2.0.2 |
|---|---|---|
| Network intents | `network_intents`, a list of any length, sent as the template's `intentList` | One converged intent, or Management and Compute plus Storage |
| Solution Builder Extension | `sbe_partner_info`, sent as the template's `sbePartnerInfo` | None |
| Arc machine names | `servers[].arc_machine_name`. After zero touch provisioning the Arc machine is not named after the node | The name of the server |
| Edge devices | One PUT for each machine, before the validation | None |
| Machine roles | Key Vault Secrets User, Azure Stack HCI Device Management Role and Azure Stack HCI Connected InfraVMs, on the resource group | Key Vault Secrets User, on the vault |
| Existing role assignments | An assignment that something else made at the resource group is read and left alone | The apply fails with `RoleAssignmentExists` |
| Key Vault secrets | Written through Azure Resource Manager, as in the template. No data-plane role on the new vault is needed | Written through the vault's data plane |
| `DefaultARBApplication` secret and the service principal inputs | Removed. The template does not have them | Required inputs |
| API version of the cluster and the deployment | 2025-09-15-preview, the version of the template | Older |
| Defaults | None. The root gives every value | Many |
| Telemetry, lock, upgrade mode, random suffix | Removed | Present |

## What the template has and this module does not

- The diagnostic storage account and the diagnostic setting of the Key Vault.
- Local identity, SAN storage, fixed storage addresses, a file share witness, and partner credentials of the Solution Builder Extension. Use the ARM route for those.

## Fixed values

These are not inputs, because Microsoft's template fixes them: the role definition IDs, the application ID of the Azure Local resource provider, the API versions, the names of the secrets, HVCI, DRTM and side channel mitigation (on), and the deployment configuration version.

## Tests

```powershell
terraform init -backend=false
terraform test
```

`tests/module.tftest.hcl` has 7 runs and does not sign in. One run uses the real `azapi` provider at plan time, which checks every request body against the API schema that the provider carries.
