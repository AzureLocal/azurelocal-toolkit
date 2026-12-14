# arc-gateway

The Azure Arc gateway (`Microsoft.HybridCompute/gateways`), through the azapi provider (azurerm has no resource for it).

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 04 task 08 (Arc gateway). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-04-azure-management-infrastructure/02-manual-deployment/task-08-arc-gateway`.

## Providers

azapi `~> 2.12`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `name` | `string` | yes | Name of the Azure Arc gateway resource (networking.outbound.arc_gateway.name). Letters, digits, hyphen, underscore and dot. |
| `resource_group_id` | `string` | yes | Resource ID of the resource group that holds the gateway (networking.outbound.arc_gateway.resource_group, in the subscription of the machines). |
| `location` | `string` | yes | Azure region of the gateway (azure.location). |
| `allowed_features` | `list(string)` | yes | Features the gateway enables. Use ["*"] to enable all, as az arcgateway create does. |
| `tags` | `map(string)` | yes | Tags of the gateway (the tags section of infrastructure.yml). |

## Outputs

| Name | Description |
|---|---|
| `id` | Resource ID of the Arc gateway (the value of arc_gateway_id in the ARM deployment parameters). |
| `gateway_id` | The gatewayId property of the Arc gateway. |
| `gateway_endpoint` | The endpoint machines connect through. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "arc_gateway" {
  source = "../../modules/arc-gateway"

  name              = "arcgw-example-001"
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-hub-001"
  location          = "eastus"
  allowed_features  = ["*"]
  tags              = { environment = "example" }
}
```

## Notes

Creation takes 10 to 30 minutes. Use the `id` output as the Arc gateway resource ID of the ARM deployment parameters.
