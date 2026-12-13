output "id" {
  description = "Resource ID of the Arc gateway (the value of arc_gateway_id in the ARM deployment parameters)."
  value       = azapi_resource.gateway.id
}

output "gateway_id" {
  description = "The gatewayId property of the Arc gateway."
  value       = azapi_resource.gateway.output.properties.gatewayId
}

output "gateway_endpoint" {
  description = "The endpoint machines connect through."
  value       = azapi_resource.gateway.output.properties.gatewayEndpoint
}
