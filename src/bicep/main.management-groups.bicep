// Scenario: tenant level of the landing zone — management groups, new subscriptions and the placement of subscriptions.
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/governance/management-groups/overview
// Implementation guide: Azure foundation, phase 01 (landing zones), tasks 01 and 02 (full deployment).
// Deploy at tenant scope:  az deployment tenant create --location <region> --template-file main.management-groups.bicep --parameters parameters/management-groups.example.bicepparam
targetScope = 'tenant'

import { managementGroupType, subscriptionType } from 'modules/management-groups.bicep'

@description('landing_zone.management_groups[]')
param managementGroups managementGroupType[] = []

@description('landing_zone.subscriptions[]')
param subscriptions subscriptionType[] = []

module landingZoneGroups 'modules/management-groups.bicep' = {
  name: 'landing-zone-management-groups'
  params: {
    managementGroups: managementGroups
    subscriptions: subscriptions
  }
}

output managementGroupNames array = landingZoneGroups.outputs.managementGroupNames
output newSubscriptionAliasNames array = landingZoneGroups.outputs.newSubscriptionAliasNames
