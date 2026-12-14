// Azure Arc gateway (networking.outbound.arc_gateway): reduces the endpoints the machines reach through the firewall.
// Scripts: New-ArcGateway.ps1 (phase 04, task 08). It creates the Microsoft.HybridCompute/gateways resource of the Public type; it does
// not point the machines at the gateway (the OS configuration and the Arc registration do that). Creation takes about 9 to 10 minutes, up to 2 hours while Azure Front Door changes are in effect (Learn: azure-local/deploy/deployment-azure-arc-gateway-overview).
// API version 2025-06-01 is the stable one with the same properties (gatewayType, allowedFeatures): https://learn.microsoft.com/azure/templates/microsoft.hybridcompute/2025-06-01/gateways
// Not converted to the Azure Verified Module (AVM) avm/res/hybrid-compute/gateway 0.3.0 (https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/hybrid-compute/gateway):
// it creates the same resource (gatewayType Public, allowedFeatures '*') but its README lists API version 2026-07-15, and this template keeps the stable 2025-06-01 on purpose (tests/bicep checks it).
targetScope = 'resourceGroup'

@description('networking.outbound.arc_gateway.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

resource arcGateway 'Microsoft.HybridCompute/gateways@2025-06-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    gatewayType: 'Public'
    allowedFeatures: [
      '*'
    ]
  }
}

output id string = arcGateway.id
