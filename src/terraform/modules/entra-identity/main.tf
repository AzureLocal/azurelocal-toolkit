# =============================================================================
# entra-identity - the deployment service principal and the Entra security
# groups (task: 02-azure-foundation phase 03, New-AzureLocalDeploymentServicePrincipal.ps1
# and New-EntraSecurityGroups.ps1). The service principal has a federated
# credential and NEVER a client secret: this module has no azuread_application_password.
# Its Azure roles are assigned by the identity module (deployment_spn_object_id).
#
# Built from Microsoft's standard:
#   Microsoft Learn: Configure an app to trust an external identity provider (federated identity credential)
#     https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust
# Azure Verified Modules (AVM): none. The AVM Terraform resource index has no module for a Microsoft Entra application, service principal
# or group (AVM resource modules are for Azure resources), so the module uses the hashicorp/azuread provider.
# =============================================================================

data "azuread_client_config" "current" {}

resource "azuread_application" "deployment" {
  display_name = var.deployment_identity.name
  owners       = [data.azuread_client_config.current.object_id]
}

resource "azuread_service_principal" "deployment" {
  client_id = azuread_application.deployment.client_id
  owners    = [data.azuread_client_config.current.object_id]
}

resource "azuread_application_federated_identity_credential" "deployment" {
  application_id = azuread_application.deployment.id
  display_name   = var.deployment_identity.federated_credential.name
  issuer         = var.deployment_identity.federated_credential.issuer
  subject        = var.deployment_identity.federated_credential.subject
  audiences      = [var.deployment_identity.federated_credential.audience]
}

resource "azuread_group" "security" {
  for_each = { for g in var.security_groups : g.name => g }

  display_name     = each.value.name
  description      = each.value.description
  security_enabled = true
  owners           = [data.azuread_client_config.current.object_id]
}

resource "azuread_group_member" "members" {
  for_each = merge([
    for g in var.security_groups : {
      for m in coalesce(g.members, []) : "${g.name}/${m}" => { group = g.name, member = m }
    }
  ]...)

  group_object_id  = azuread_group.security[each.value.group].object_id
  member_object_id = each.value.member
}
