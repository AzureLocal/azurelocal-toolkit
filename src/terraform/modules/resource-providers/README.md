# resource-providers

Registers the resource providers Azure Local needs (and optional preview features) in the subscription.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 02 resource providers: task 01 (register), task 02 (verify: `terraform plan` shows no change once they are registered). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-02-resource-providers`.

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `resource_providers` | `set(string)` | yes | Resource provider namespaces to register in the subscription of the azurerm provider. The toolkit's one list is Get-AzlArmMandatoryProvider (13 providers), plus Get-AzlSimplifiedProvisioningProvider when scenario.os_install is simplified. |
| `provider_features` | `map(set(string))` | yes | Preview features to register with a provider: provider namespace to the set of feature names (for example Microsoft.DeviceOnboarding to AzureLocalZTP). A namespace here must also be in resource_providers. |

## Outputs

| Name | Description |
|---|---|
| `registered_providers` | The namespaces this module registers. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "resource_providers" {
  source = "../../modules/resource-providers"

  resource_providers = ["Microsoft.AzureStackHCI", "Microsoft.HybridCompute", "Microsoft.GuestConfiguration", "Microsoft.DeviceOnboarding"]
  provider_features  = { "Microsoft.DeviceOnboarding" = ["AzureLocalZTP"] }
}
```

## Notes

Set `resource_provider_registrations = "none"` in the root's `provider "azurerm"` block so the provider does not register the same namespaces. The list is the toolkit's one list (`Get-AzlArmMandatoryProvider`); the module has no list of its own.
