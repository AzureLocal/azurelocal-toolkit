variable "name" {
  type        = string
  description = "Name of the Azure Arc gateway resource (networking.outbound.arc_gateway.name). Letters, digits, hyphen, underscore and dot."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]+$", var.name))
    error_message = "The Arc gateway name may hold letters, digits, hyphens, underscores and dots only."
  }
}

variable "resource_group_id" {
  type        = string
  description = "Resource ID of the resource group that holds the gateway (networking.outbound.arc_gateway.resource_group, in the subscription of the machines)."
}

variable "location" {
  type        = string
  description = "Azure region of the gateway (azure.location)."
}

variable "allowed_features" {
  type        = list(string)
  description = "Features the gateway enables. Use [\"*\"] to enable all, as az arcgateway create does."
}

variable "tags" {
  type        = map(string)
  description = "Tags of the gateway (the tags section of infrastructure.yml)."
}
