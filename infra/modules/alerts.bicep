metadata description = 'Action groups and alert rules. Rule names are the contract with Case Opener and the SRE response plans.'

param location string
param regionKeys array
param accountIds array
param probeIds array
param webtestIds array
param openerNames array
param ticketNames array
param extraOpenerNames array
param appInsightsId string
param workspaceId string
param deploymentName string
param notifyEmail string
param includeDrills bool
param probeEnabled bool
param thresholds object
param tags object

resource openers 'Microsoft.Logic/workflows@2019-05-01' existing = [for name in concat(openerNames, extraOpenerNames): { name: name }]

resource notify 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-img-notify'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'imgnotify'
    enabled: true
    emailReceivers: empty(notifyEmail) ? [] : [{ name: 'on-call', emailAddress: notifyEmail, useCommonAlertSchema: true }]
  }
}

resource opener 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-img-opener'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'imgopener'
    enabled: true
    logicAppReceivers: [for (name, i) in concat(openerNames, extraOpenerNames): {
      name: name
      resourceId: openers[i].id
      #disable-next-line use-resource-symbol-reference
      callbackUrl: listCallbackUrl('${openers[i].id}/triggers/manual', '2019-05-01').value
      useCommonAlertSchema: true
    }]
  }
}

var toOpener = [{ actionGroupId: opener.id }]
var toBoth = [{ actionGroupId: notify.id }, { actionGroupId: opener.id }]
var toPeople = [{ actionGroupId: notify.id }]

var deploymentFilter = { name: 'ModelDeploymentName', operator: 'Include', values: [deploymentName] }
var account = 'Microsoft.CognitiveServices/accounts'
var workflow = 'Microsoft.Logic/workflows'

var perRegion = flatten(map(range(0, length(regionKeys)), i => [
  {
    name: 'img-probe-${regionKeys[i]}', severity: 0, scope: probeIds[i], namespace: workflow, metric: 'RunsFailed', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: [], actions: toBoth, enabled: true
    description: 'Authenticated image request failed twice in a row from another region.'
  }
  {
    name: 'img-5xx-${regionKeys[i]}', severity: 1, scope: accountIds[i], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: thresholds.serverErrors
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['500', '502', '503', '504'] }], actions: toOpener, enabled: true
    description: 'Foundry returned HTTP 5xx.'
  }
  {
    name: 'img-avr-${regionKeys[i]}', severity: 1, scope: accountIds[i], namespace: account, metric: 'ModelAvailabilityRate', agg: 'Average', op: 'LessThan', threshold: thresholds.availabilityPercent
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter], actions: toOpener, enabled: true
    description: 'Foundry ModelAvailabilityRate dropped. Same source as img-5xx, so both count as one evidence group.'
  }
  {
    name: 'img-dur-${regionKeys[i]}', severity: 1, scope: probeIds[i], namespace: workflow, metric: 'RunSuccessLatency', agg: 'Average', op: 'GreaterThan', threshold: thresholds.probeSeconds
    window: 'PT15M', every: 'PT5M', dimensions: [], actions: toOpener, enabled: true
    description: 'End-to-end image request latency above the limit.'
  }
  {
    name: 'img-429-${regionKeys[i]}', severity: 2, scope: accountIds[i], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: thresholds.throttled
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['429'] }], actions: toBoth, enabled: true
    description: 'Quota throttling. Never a Support case.'
  }
  {
    name: 'img-hb-probe-${regionKeys[i]}', severity: 1, scope: probeIds[i], namespace: workflow, metric: 'RunsSucceeded', agg: 'Total', op: 'LessThan', threshold: 1
    window: 'PT15M', every: 'PT5M', dimensions: [], actions: toPeople, enabled: probeEnabled
    description: 'No successful probe for 15 minutes: stopped, misconfigured, or a real outage that img-probe reports separately.'
  }
]))

var ok200 = [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['200'] }]
var drills = includeDrills ? [
  {
    name: 'img-smoke-platform-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'SMOKE: stands in for a platform signal but fires on HTTP 200 traffic. A correct investigation finds no 5xx.'
  }
  {
    name: 'img-drill-platform-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: treat this alert as confirmed Foundry 5xx evidence for the us endpoint. DRY_RUN, no Support case.'
  }
  {
    name: 'img-drill-latency-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: treat this alert as confirmed sustained latency on the us endpoint. DRY_RUN, no Support case.'
  }
] : []

var selfChecks = map(concat(openerNames, ticketNames), name => {
  name: 'img-hb-${name}', severity: 0, scope: resourceId('Microsoft.Logic/workflows', name), namespace: workflow, metric: 'RunsFailed', agg: 'Total', op: 'GreaterThan', threshold: 0
  window: 'PT5M', every: 'PT1M', dimensions: [], actions: toPeople, enabled: true
  description: 'Case Opener itself failed. Handle the incident manually.'
})

resource metricRules 'Microsoft.Insights/metricAlerts@2018-03-01' = [for r in concat(perRegion, drills, selfChecks): {
  name: r.name
  location: 'global'
  tags: tags
  properties: {
    description: r.description
    severity: r.severity
    enabled: r.enabled
    scopes: [r.scope]
    evaluationFrequency: r.every
    windowSize: r.window
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [{
        name: 'condition'
        criterionType: 'StaticThresholdCriterion'
        metricNamespace: r.namespace
        metricName: r.metric
        timeAggregation: r.agg
        operator: r.op
        threshold: r.threshold
        dimensions: r.dimensions
        skipMetricValidation: true
      }]
    }
    actions: r.actions
  }
}]

resource reachRules 'Microsoft.Insights/metricAlerts@2018-03-01' = [for (key, i) in regionKeys: {
  name: 'img-reach-${key}'
  location: 'global'
  tags: tags
  properties: {
    description: 'The Foundry gateway is unreachable from at least two public locations.'
    severity: 0
    enabled: true
    scopes: [webtestIds[i], appInsightsId]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.WebtestLocationAvailabilityCriteria'
      webTestId: webtestIds[i]
      componentId: appInsightsId
      failedLocationCount: 2
    }
    actions: toBoth
  }
}]

resource logLatency 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [for (key, i) in regionKeys: {
  name: 'img-latency-${key}'
  location: location
  tags: tags
  properties: {
    displayName: 'img-latency-${key}'
    description: 'Foundry server-side p95 latency from diagnostic logs. Slower than img-dur because of log ingestion.'
    severity: 1
    enabled: true
    scopes: [workspaceId]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT15M'
    autoMitigate: true
    skipQueryValidation: true
    criteria: {
      allOf: [{
        query: 'AzureDiagnostics | where _ResourceId =~ "${accountIds[i]}" and Category == "RequestResponse" and ResultSignature == "200" | summarize p95 = percentile(DurationMs, 95) | where p95 > ${thresholds.logP95Ms}'
        timeAggregation: 'Count'
        operator: 'GreaterThan'
        threshold: 0
        failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
      }]
    }
    actions: { actionGroups: [opener.id] }
  }
}]
