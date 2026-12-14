// Azure Arc gateway (networking.outbound.arc_gateway): reduces the endpoints the machines reach through the firewall.
// Scripts: New-ArcGateway.ps1 (phase 04, task 08). It creates the Microsoft.HybridCompute/gateways resource of the Public type; it does
// not point the machines at the gateway (the OS configuration and the Arc registration do that). Creation takes about 9 to 10 minutes, up to 2 hours while Azure Front Door changes are in effect (Learn: azure-local/deploy/deployment-azure-arc-gateway-overview).
// Uses the Azure Verified Module (AVM) avm/res/hybrid-compute/gateway, version 0.3.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/hybrid-compute/gateway
// The module creates the same resource type with gatewayType Public and allowedFeatures '*' (its defaults, passed here so the file says so). The AVM README
// lists API version 2026-07-15 for the resource; the toolkit template used 2025-06-01, a stable version with the same properties.
targetScope = 'resourceGroup'

@description('networking.outbound.arc_gateway.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

module arcGateway 'br/public:avm/res/hybrid-compute/gateway:0.3.0' = {
  name: 'avm-arc-gateway'
  params: {
    name: name
    location: location
    tags: tags
    gatewayType: 'Public'
    allowedFeatures: [
      '*'
    ]
    enableTelemetry: false
  }
}

output id string = arcGateway.outputs.resourceId
