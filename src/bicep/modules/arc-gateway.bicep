// Azure Arc gateway (networking.outbound.arc_gateway): reduces the endpoints the machines reach through the firewall.
// Scripts: New-ArcGateway.ps1 (phase 04, task 08). It creates the Microsoft.HybridCompute/gateways resource of the Public type; it does
// not point the machines at the gateway (the OS configuration and the Arc registration do that). Creation takes 10 to 30 minutes.
targetScope = 'resourceGroup'

@description('networking.outbound.arc_gateway.name')
param name string

@description('azure.location')
param location string = resourceGroup().location

@description('tags (file level)')
param tags object = {}

resource arcGateway 'Microsoft.HybridCompute/gateways@2024-07-31-preview' = {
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
