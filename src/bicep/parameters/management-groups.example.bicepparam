// Example values only (fictional Contoso names; the all-zero GUID is a placeholder). Replace them with the values of your infrastructure.yml.
using '../main.management-groups.bicep'

param managementGroups = [
  {
    name: 'mg-contoso'
    displayName: 'Contoso'
    parent: ''
  }
  {
    name: 'mg-contoso-platform'
    displayName: 'Platform'
    parent: 'mg-contoso'
  }
  {
    name: 'mg-contoso-landing-zones'
    displayName: 'Landing Zones'
    parent: 'mg-contoso'
  }
]

param subscriptions = [
  {
    name: 'sub-contoso-connectivity'
    id: '00000000-0000-0000-0000-000000000000'
    managementGroup: 'mg-contoso-platform'
  }
  {
    name: 'sub-contoso-azure-local'
    billingScope: '/providers/Microsoft.Billing/billingAccounts/1234567/enrollmentAccounts/7654321'
    workload: 'Production'
    managementGroup: 'mg-contoso-landing-zones'
  }
]
