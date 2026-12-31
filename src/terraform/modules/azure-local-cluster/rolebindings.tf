# =============================================================================
# azure-local-cluster - the role assignments of the template, on the resource group
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

# Azure refuses a second assignment of the same role to the same principal at the same scope (RoleAssignmentExists), and
# some of these exist before this apply: zero touch provisioning assigns the resource provider its role, and an operator
# can assign roles beforehand. So the assignments on the resource group are read first, and one that something else made
# is left alone. An assignment made here has a name derived from what it assigns, so the next plan knows it again.
data "azurerm_role_assignments" "resource_group" {
  scope          = var.resource_group_id
  limit_at_scope = true
}

data "azuread_service_principal" "hci_rp" {
  count = var.hci_resource_provider_object_id == "" ? 1 : 0

  client_id = "1412d89f-b8a8-4111-b4fd-e82905cbd85d"
}

locals {
  hci_rp_object_id = var.hci_resource_provider_object_id == "" ? data.azuread_service_principal.hci_rp[0].object_id : var.hci_resource_provider_object_id

  # Role IDs as in the template.
  hci_rp_role = "f5819b54-e033-4d82-ac66-4fec3cbf3f4c" # Azure Connected Machine Resource Manager
  machine_roles = {
    secrets_user      = "4633458b-17de-408a-b874-0445c86b69e6" # Key Vault Secrets User
    device_management = "865ae368-6a45-4bd1-8fbf-0d5151f56fc1" # Azure Stack HCI Device Management Role
    infra_vms         = "c99c945f-8bd1-4fb1-a903-01460aae6068" # Azure Stack HCI Connected InfraVMs
  }

  wanted_assignments = merge(
    { hci_rp = { principal = local.hci_rp_object_id, role = local.hci_rp_role } },
    {
      for pair in setproduct(var.servers[*].name, keys(local.machine_roles)) :
      "${pair[0]}/${pair[1]}" => {
        principal = data.azurerm_arc_machine.arcservers[pair[0]].identity[0].principal_id
        role      = local.machine_roles[pair[1]]
      }
    }
  )
  assignment_names = {
    for key, wanted in local.wanted_assignments :
    key => uuidv5("url", lower("${var.resource_group_id}/${wanted.principal}/${wanted.role}"))
  }
  # principal/role of the assignments at exactly this scope (inherited ones do not conflict) that were not made here.
  made_elsewhere = [
    for found in data.azurerm_role_assignments.resource_group.role_assignments :
    lower("${found.principal_id}/${reverse(split("/", found.role_definition_id))[0]}")
    if lower(found.role_assignment_scope) == lower(var.resource_group_id) && !contains(values(local.assignment_names), lower(found.role_assignment_name))
  ]
  assignments_to_make = {
    for key, wanted in local.wanted_assignments : key => wanted
    if !contains(local.made_elsewhere, lower("${wanted.principal}/${wanted.role}"))
  }
}

resource "azurerm_role_assignment" "hci_resource_provider" {
  for_each = { for key, wanted in local.assignments_to_make : key => wanted if key == "hci_rp" }

  name               = local.assignment_names[each.key]
  scope              = var.resource_group_id
  role_definition_id = "${local.subscription_scope}/providers/Microsoft.Authorization/roleDefinitions/${each.value.role}"
  principal_id       = each.value.principal
  principal_type     = "ServicePrincipal"
}

# The identity of each machine. The released module assigns only Key Vault Secrets User, on the vault.
resource "azurerm_role_assignment" "machine" {
  for_each = { for key, wanted in local.assignments_to_make : key => wanted if key != "hci_rp" }

  name               = local.assignment_names[each.key]
  scope              = var.resource_group_id
  role_definition_id = "${local.subscription_scope}/providers/Microsoft.Authorization/roleDefinitions/${each.value.role}"
  principal_id       = each.value.principal
  principal_type     = "ServicePrincipal"
}
