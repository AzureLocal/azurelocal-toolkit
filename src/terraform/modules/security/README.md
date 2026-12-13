# security

Defender for Cloud security contact and Azure Policy assignments (subscription and resource group scope).

## Guide task covered

- Azure Policy and Defender for Cloud work of `scripts/deploy/05-operational-foundations/phase-04-security-governance` (guide: 02-azure-foundation phase 05 covers PIM and Conditional Access, which this module does not). No paid Defender plan is turned on.

## Providers

azurerm `~> 4.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `subscription_id` | `string` | yes | Subscription ID to apply policies to. |
| `security_contact_email` | `string` | no | Email address for Defender for Cloud security contact. |
| `alert_notifications` | `bool` | yes | Send the security contact the security alerts (security.defender_for_cloud.alert_notifications). |
| `alerts_to_admins` | `bool` | yes | Send the security alerts to the subscription owners too (security.defender_for_cloud.alerts_to_admins). |
| `policy_assignments` | `map(...)` | no | Subscription-level Azure Policy assignments by name (landing_zone.policy.assignments[]). |
| `rg_policy_assignments` | `map(...)` | no | Resource-group-level Azure Policy assignments by name (landing_zone.policy.resource_group_assignments[]); resource_group_id is the ID of the resource group the entry names. |

## Outputs

| Name | Description |
|---|---|
| `policy_assignment_ids` | Map of policy assignment name to ID. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "security" {
  source = "../../modules/security"

  subscription_id        = "00000000-0000-0000-0000-000000000000"
  security_contact_email = "security@example.com"
  alert_notifications    = true
  alerts_to_admins       = true
}
```
