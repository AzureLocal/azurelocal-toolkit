// Cost Management budgets of the landing zone (they only send e-mails; a budget never stops or deletes anything).
// Microsoft Learn (source of this file): https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets
// Scripts: Deploy-CostBudgets.ps1 (phase 01, task 04). A budget for one resource group is a subscription budget filtered to that group.
// Uses the Azure Verified Module (AVM) avm/res/consumption/budget/sub-scope, version 0.1.0 (exact pin, telemetry off):
//   https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/consumption/budget/sub-scope
// An AVM budget has one threshold type (Actual or Forecasted) for all its thresholds. A budget of this toolkit that lists
// forecastThresholds sends both kinds from one budget, which the AVM module cannot do: that budget stays on our own resource
// (Microsoft.Consumption/budgets) in this file. A budget without forecastThresholds goes through the AVM module.
// Checked against avm/res/consumption/budget 0.3.8 (the newest tag on MCR): its template is the same budget with one thresholdType
// parameter, so one notification kind per budget (API 2023-11-01). It does not remove the raw resource, so the sub-scope 0.1.0 module stays.
targetScope = 'subscription'

@export()
type budgetType = {
  @description('Name of the budget (landing_zone.budgets[].name).')
  name: string
  @description('subscription or resource_group (landing_zone.budgets[].scope).')
  scope: ('subscription' | 'resource_group')?
  @description('Name of the subscription entry (landing_zone.budgets[].subscription). Empty: this deployment.')
  subscription: string?
  @description('The resource group the budget tracks (landing_zone.budgets[].resource_group).')
  resourceGroup: string?
  @description('Amount for one time grain (landing_zone.budgets[].amount).')
  amount: int
  @description('Monthly, Quarterly or Annually (landing_zone.budgets[].time_grain).')
  timeGrain: ('Monthly' | 'Quarterly' | 'Annually')?
  @description('First day of the budget, YYYY-MM-01 (landing_zone.budgets[].start_date).')
  startDate: string?
  @description('Last day of the budget, YYYY-MM-DD (landing_zone.budgets[].end_date).')
  endDate: string?
  @description('Percentages of the actual cost that send an e-mail (landing_zone.budgets[].thresholds).')
  thresholds: int[]?
  @description('Percentages of the forecast cost that send an e-mail (landing_zone.budgets[].forecast_thresholds).')
  forecastThresholds: int[]?
  @description('E-mail addresses of every alert (landing_zone.budgets[].contact_emails).')
  contactEmails: string[]
}

@description('landing_zone.budgets[]')
param budgets budgetType[]

@description('Name of the landing_zone.subscriptions[] entry this deployment targets. Budgets that name another subscription are skipped.')
param subscriptionName string = ''

@description('Start date of a budget that sets none: the first day of the month of the deployment.')
param defaultStartDate string = utcNow('yyyy-MM-01')

var mine = filter(budgets, b => empty(b.?subscription) || empty(subscriptionName) || b.?subscription == subscriptionName)
var avmBudgets = filter(mine, b => empty(b.?forecastThresholds))
var mixedBudgets = filter(mine, b => !empty(b.?forecastThresholds))

module avmBudget 'br/public:avm/res/consumption/budget/sub-scope:0.1.0' = [
  for (b, i) in avmBudgets: {
    name: 'avm-budget-${i}'
    params: {
      name: b.name
      amount: b.amount
      resetPeriod: b.?timeGrain ?? 'Monthly'
      startDate: '${b.?startDate ?? defaultStartDate}T00:00:00Z'
      endDate: empty(b.?endDate) ? '' : '${b.?endDate}T00:00:00Z'
      thresholds: b.?thresholds ?? [80, 100]
      thresholdType: 'Actual'
      operator: 'GreaterThan'
      contactEmails: b.contactEmails
      resourceGroupFilter: (b.?scope ?? 'subscription') == 'resource_group' ? [b.?resourceGroup ?? ''] : []
      enableTelemetry: false
    }
  }
]

// Budgets with both actual and forecast thresholds (see the header): one budget, both notification kinds.
resource budget 'Microsoft.Consumption/budgets@2023-05-01' = [
  for b in mixedBudgets: {
    name: b.name
    properties: {
      category: 'Cost'
      amount: b.amount
      timeGrain: b.?timeGrain ?? 'Monthly'
      timePeriod: {
        startDate: '${b.?startDate ?? defaultStartDate}T00:00:00Z'
        endDate: empty(b.?endDate) ? null : '${b.?endDate}T00:00:00Z'
      }
      filter: (b.?scope ?? 'subscription') == 'resource_group'
        ? {
            dimensions: {
              name: 'ResourceGroupName'
              operator: 'In'
              values: [b.?resourceGroup ?? '']
            }
          }
        : null
      notifications: reduce(
        concat(
          map(b.?thresholds ?? [80, 100], t => {
            key: 'actual_${t}'
            value: {
              enabled: true
              operator: 'GreaterThan'
              threshold: t
              thresholdType: 'Actual'
              contactEmails: b.contactEmails
            }
          }),
          map(b.?forecastThresholds ?? [], t => {
            key: 'forecast_${t}'
            value: {
              enabled: true
              operator: 'GreaterThan'
              threshold: t
              thresholdType: 'Forecasted'
              contactEmails: b.contactEmails
            }
          })
        ),
        {},
        (acc, n) => union(acc, { '${n.key}': n.value })
      )
    }
  }
]

// The names are the input names: both paths create the budget under the name given.
output budgetNames array = map(mine, b => b.name)
