terraform {
  # Same constraints in every unit (see README.md, Version constraints): Terraform 1.16 is the floor of the AVM virtual machine and Log Analytics modules; AVM modules use azapi ~> 2.12.
  required_version = ">= 1.16.0, < 2.0.0"

  required_providers {
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}
