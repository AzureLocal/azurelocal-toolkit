variable "deployment_identity" {
  type = object({
    name = string
    federated_credential = object({
      name     = string
      issuer   = string
      subject  = string
      audience = string
    })
  })
  description = "The deployment service principal (azure.automation_identity, type service_principal): display name and the one federated credential (OpenID Connect) that replaces a client secret. Issuer, subject and audience must match the pipeline token character for character."
}

variable "security_groups" {
  type = list(object({
    name        = string
    description = optional(string)
    members     = optional(list(string))
  }))
  description = "Microsoft Entra security groups (identity.entra_security_groups[]): name, description and the object IDs of the members."
}
