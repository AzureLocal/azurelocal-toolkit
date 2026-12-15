mock_provider "azurerm" {}

mock_provider "azapi" {}

variables {
  subscription_id         = "00000000-0000-0000-0000-000000000000"
  tenant_id               = "00000000-0000-0000-0000-000000000000"
  location                = "example-region"
  resource_group_name     = "rg-example-devops-01"
  create_resource_group   = true
  name_prefix             = "example-runner"
  managed_identity_name   = "id-example-runner-01"
  github_repository       = "example-owner/example-repository"
  github_environments     = ["operations", "deploy"]
  key_vault_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-example-devops-01/providers/Microsoft.KeyVault/vaults/kv-example-devops-01"
  create_network          = true
  network_address_space   = ["192.0.2.0/24"]
  subnet_address_prefixes = ["192.0.2.0/25"]
  admin_ssh_public_key    = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA example"
}

run "environment_scoped_identity" {
  command = plan

  assert {
    condition = output.federated_subjects == [
      "repo:example-owner/example-repository:environment:operations",
      "repo:example-owner/example-repository:environment:deploy",
    ]
    error_message = "Federated subjects must match the configured GitHub environments."
  }

  assert {
    condition     = length(output.federated_subjects) == length(var.github_environments)
    error_message = "Each GitHub environment must have a federated subject."
  }

  assert {
    condition     = output.role_assignment_scopes == [var.key_vault_id]
    error_message = "With no additional role assignments, only the key vault scope should be present."
  }
}

run "additional_role_is_scoped" {
  command = plan

  variables {
    role_assignments = [
      {
        scope                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-example-devops-01"
        role_definition_name = "Reader"
      },
    ]
  }

  assert {
    condition = contains(
      output.role_assignment_scopes,
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-example-devops-01"
    )
    error_message = "The additional role assignment scope must be included."
  }

  assert {
    condition     = length(output.role_assignment_scopes) == 2
    error_message = "The key vault and additional role assignment scopes must both be present."
  }
}

run "reject_empty_environments" {
  command = plan

  variables {
    github_environments = []
  }

  expect_failures = [var.github_environments]
}

run "reject_invalid_repository" {
  command = plan

  variables {
    github_repository = "not-a-repository"
  }

  expect_failures = [var.github_repository]
}

run "reject_bad_key_vault_id" {
  command = plan

  variables {
    key_vault_id = "not-an-arm-id"
  }

  expect_failures = [var.key_vault_id]
}
