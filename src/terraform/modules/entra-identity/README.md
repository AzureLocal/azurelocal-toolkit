# entra-identity

The deployment service principal (app registration, service principal, one federated credential) and Microsoft Entra security groups.

## Guide task covered

- Implementation guide: 02-azure-foundation, phase 03 RBAC and permissions: task 01 (deployment service principal), task 02 (Entra security groups). PowerShell equivalent: `scripts/deploy/02-azure-foundation/phase-03-rbac-permissions`.

## Providers

azuread `~> 3.0`. Sign-in is by the root module's provider (OpenID Connect, `use_oidc = true`): the module configures no provider and takes no credential.

## Inputs

The values come from `infrastructure.yml` through the generated `terraform.tfvars.json` (see the [Terraform README](../../README.md)). A "yes" in Required means the variable has no default.

| Name | Type | Required | Description |
|---|---|---|---|
| `deployment_identity` | `object(...)` | yes | The deployment service principal (azure.automation_identity, type service_principal): display name and the one federated credential (OpenID Connect) that replaces a client secret. Issuer, subject and audience must match the pipeline token character for character. |
| `security_groups` | `list(...)` | yes | Microsoft Entra security groups (identity.entra_security_groups[]): name, description and the object IDs of the members. |

## Outputs

| Name | Description |
|---|---|
| `deployment_client_id` | Application (client) ID of the deployment service principal (not a secret; the pipeline's ARM_CLIENT_ID). |
| `deployment_spn_object_id` | Object ID of the deployment service principal: the value of deployment_spn_object_id of the identity module. |
| `security_group_object_ids` | Object IDs of the security groups, keyed by name. |

## Example

Fictional names and documentation address ranges (198.51.100.0/24).

```hcl
module "entra_identity" {
  source = "../../modules/entra-identity"

  deployment_identity = {
    name = "sp-example-deploy"
    federated_credential = {
      name     = "github-main"
      issuer   = "https://token.actions.githubusercontent.com"
      subject  = "repo:example-org/example-repo:ref:refs/heads/main"
      audience = "api://AzureADTokenExchange"
    }
  }
  security_groups = [{ name = "sg-example-azl-admins", description = "Example Azure Local administrators", members = [] }]
}
```

## Notes

The module never creates a client secret: the toolkit forbids one, so there is no `azuread_application_password` here. The signed-in identity needs permission to create app registrations in Entra ID. Pass `deployment_spn_object_id` to the identity module to grant the roles.
