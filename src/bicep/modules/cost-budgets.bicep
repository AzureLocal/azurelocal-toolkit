// Cost Management budgets of the landing zone (they only send e-mails; a budget never stops or deletes anything).
// Scripts: Deploy-CostBudgets.ps1 (phase 01, task 04). A budget for one resource group is a subscription budget filtered to that group.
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

resource budget 'Microsoft.Consumption/budgets@2023-05-01' = [
  for b in mine: {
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

output budgetNames array = [for (b, i) in mine: budget[i].name]
