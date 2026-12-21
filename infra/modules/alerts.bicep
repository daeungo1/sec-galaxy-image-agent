// Action Groups and alert rules.
//
// Rule names are a contract: img-<signal>-<region>. The Case Opener maps a rule name to its evidence group through
// the signal map in main.bicep, and the SRE Agent response plan picks up every rule whose name contains "img-"
// (except img-hb-*, which only pages people). Rename a rule and both stop seeing it.
//
// Where alerts go
//   toOpener  Case Opener only (the case path)
//   toBoth    Case Opener and on-call people (signals listed in onCallSignals, from config/alert-criteria.json)
//   toPeople  on-call people only (heartbeats and self-checks; never a case)
// Alert severity (0 or 1) selects the SRE Agent response plan (Sev0, Sev1); the case Sev A/B/C comes from the Case Opener.
// Every rule is stateful (autoMitigate): it fires once, then resolves when the condition clears.
metadata description = 'Action groups and alert rules. Rule names are the contract with Case Opener and the SRE response plans.'

param location string
param regionKeys array
param accountIds array
param probeIds array
param webtestIds array
param openerNames array
param ticketNames array
@description('Notifier workflow (Slack and webhook reports). Empty: no self-check for it.')
param notifierName string = ''
param extraOpenerNames array
param appInsightsId string
param workspaceId string
param deploymentName string
param notifyEmail string
@secure()
@description('On-call receivers: { emails: [..], sms: [{ countryCode, phoneNumber }], voice: [{ countryCode, phoneNumber }] }.')
param onCall object
param includeDrills bool
param probeEnabled bool
@description('Rule signals that also page the on-call people (config/alert-criteria.json onCallSignals), for example 429 or latcrit.')
param onCallSignals array

@description('Thresholds from main.bicep (SAMPLE values).')
param thresholds object
@description('''Rate (%) rules from diagnostic logs instead of the 5xx and 429 count rules (main.bicep useRateAlerts).
High-traffic deployments always see a few 5xx and 429; a share with a minimum volume is the steadier signal.''')
param useRateAlerts bool = false
@description('minRequests, errorRatePercent, throttleRatePercent, throttleCritRatePercent, keepCountCrit (main.bicep).')
param rateThresholds object = {}
param tags object

resource openers 'Microsoft.Logic/workflows@2019-05-01' existing = [for name in concat(openerNames, extraOpenerNames): { name: name }]

// The same address in notifyEmail and onCall.emails is sent once.
var onCallEmails = filter(onCall.?emails ?? [], e => !empty(e) && toLower(e) != toLower(notifyEmail))
var onCallSms = onCall.?sms ?? []
var onCallVoice = onCall.?voice ?? []

// CUSTOMIZE: people-facing receivers. Mail, SMS and voice come from onCall in the config file; add an ITSM webhook or
// Teams (through a Logic App) here.
resource notify 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-img-notify'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'imgnotify'
    enabled: true
    emailReceivers: concat(
      empty(notifyEmail) ? [] : [{ name: 'on-call', emailAddress: notifyEmail, useCommonAlertSchema: true }],
      map(range(0, length(onCallEmails)), i => { name: 'on-call-mail-${i + 1}', emailAddress: onCallEmails[i], useCommonAlertSchema: true })
    )
    smsReceivers: map(range(0, length(onCallSms)), i => { name: 'on-call-sms-${i + 1}', countryCode: onCallSms[i].countryCode, phoneNumber: onCallSms[i].phoneNumber })
    voiceReceivers: map(range(0, length(onCallVoice)), i => { name: 'on-call-voice-${i + 1}', countryCode: onCallVoice[i].countryCode, phoneNumber: onCallVoice[i].phoneNumber })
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

// Foundry metrics are filtered to the image deployment, so other deployments on the account cannot raise these alerts.
var deploymentFilter = { name: 'ModelDeploymentName', operator: 'Include', values: [deploymentName] }
var account = 'Microsoft.CognitiveServices/accounts'
var workflow = 'Microsoft.Logic/workflows'

// Metric rules per region. Metrics arrive within about a minute, so these are the fastest signals.
// CUSTOMIZE: add, remove or retune rules here. Keep the name pattern img-<signal>-<region>, register the prefix in the
// signal map (main.bicep) and describe the signal in the agent skill. Thresholds come from main.bicep.
var perRegion = flatten(map(range(0, length(regionKeys)), i => [
  {
    name: 'img-probe-${regionKeys[i]}', severity: 0, scope: probeIds[i], namespace: workflow, metric: 'RunsFailed', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: [], actions: (contains(onCallSignals, 'probe') ? toBoth : toOpener), enabled: true
    description: 'Authenticated image request failed twice in a row from another region.'
  }
  {
    name: 'img-5xx-${regionKeys[i]}', severity: 1, scope: accountIds[i], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: thresholds.serverErrors
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['500', '502', '503', '504'] }], actions: (contains(onCallSignals, '5xx') ? toBoth : toOpener), enabled: !useRateAlerts
    description: 'Foundry returned HTTP 5xx. One is enough for Sev B.'
  }
  {
    name: 'img-avr-${regionKeys[i]}', severity: 1, scope: accountIds[i], namespace: account, metric: 'ModelAvailabilityRate', agg: 'Average', op: 'LessThan', threshold: thresholds.availabilityPercent
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter], actions: (contains(onCallSignals, 'avr') ? toBoth : toOpener), enabled: true
    description: 'Foundry ModelAvailabilityRate dropped. Same source as img-5xx, so both count as one evidence group.'
  }
  {
    name: 'img-dur-${regionKeys[i]}', severity: 1, scope: probeIds[i], namespace: workflow, metric: 'RunSuccessLatency', agg: 'Average', op: 'GreaterThan', threshold: thresholds.probeSeconds
    window: 'PT15M', every: 'PT5M', dimensions: [], actions: (contains(onCallSignals, 'dur') ? toBoth : toOpener), enabled: true
    description: 'End-to-end image request latency above the limit.'
  }
  {
    name: 'img-429-${regionKeys[i]}', severity: 1, scope: accountIds[i], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: thresholds.throttled
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['429'] }], actions: (contains(onCallSignals, '429') ? toBoth : toOpener), enabled: !useRateAlerts
    description: 'HTTP 429 above the Sev B limit in 5 minutes. Alone it is Sev B; with latency or an availability signal it is Sev A.'
  }
  {
    name: 'img-429crit-${regionKeys[i]}', severity: 0, scope: accountIds[i], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: thresholds.throttledCrit
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['429'] }], actions: (contains(onCallSignals, '429crit') ? toBoth : toOpener), enabled: !useRateAlerts || (rateThresholds.?keepCountCrit ?? true)
    // With rate rules on, this count rule stays as a fast backstop (metrics arrive before logs): set throttledCrit high.
    description: 'HTTP 429 above the Sev A limit in 5 minutes. Sev A on its own.'
  }
  {
    name: 'img-hb-probe-${regionKeys[i]}', severity: 1, scope: probeIds[i], namespace: workflow, metric: 'RunsSucceeded', agg: 'Total', op: 'LessThan', threshold: 1
    window: 'PT15M', every: 'PT5M', dimensions: [], actions: toPeople, enabled: probeEnabled
    description: 'No successful probe for 15 minutes: stopped, misconfigured, or a real outage that img-probe reports separately.'
  }
]))

// Lab only (includeDrills). Foundry cannot be made to fail on demand, so drills stand in for the signals.
// A fork may delete this block together with the img-drill/img-smoke entries of the signal map and skill section 6:
//   img-drill-5xx-us   fires on HTTP 400 (send invalid requests) and resolves on its own: the drill for 5xx
//   img-drill-*-us     fire on HTTP 200 traffic; created disabled and switched on by tests/drill.py
//   img-smoke-*-us     look like a platform signal but have nothing behind them: the agent should answer no_case
// The SRE Agent skill treats a rule named img-drill-* whose description starts with "DRILL:" as confirmed evidence.
var ok200 = [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['200'] }]
var drills = includeDrills ? [
  {
    name: 'img-smoke-platform-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'SMOKE: stands in for a platform signal but fires on HTTP 200 traffic. A correct investigation finds no 5xx.'
  }
  {
    name: 'img-drill-5xx-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: [deploymentFilter, { name: 'StatusCode', operator: 'Include', values: ['400'] }], actions: toOpener, enabled: true
    description: 'DRILL: treat this alert as confirmed Foundry 5xx evidence for the us endpoint. The drill sends invalid requests (HTTP 400) because Foundry cannot be made to return 5xx; it resolves on its own 5 minutes after the last one.'
  }
  {
    name: 'img-drill-platform-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: treat this alert as confirmed Foundry 5xx evidence for the us endpoint.'
  }
  {
    name: 'img-drill-latency-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: treat this alert as confirmed sustained latency on the us endpoint.'
  }
  {
    name: 'img-drill-probe-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: treat this alert as a confirmed probe failure on the us endpoint (two image requests in a row got no response).'
  }
  {
    name: 'img-drill-reach-us', severity: 1, scope: accountIds[0], namespace: account, metric: 'ModelRequests', agg: 'Total', op: 'GreaterThan', threshold: 0
    window: 'PT5M', every: 'PT1M', dimensions: ok200, actions: toOpener, enabled: false
    description: 'DRILL: monitoring false alarm. The availability test still answered HTTP 401 from every location, so treat reach as healthy on the us endpoint.'
  }
] : []

// Self-checks: a failed Case Opener or Ticket run means the incident must be handled by hand; a failed Notifier run
// means a Slack or webhook report did not go out (the case itself is not affected).
var selfChecks = concat(map(concat(openerNames, ticketNames), name => {
  name: 'img-hb-${name}', severity: 0, scope: resourceId('Microsoft.Logic/workflows', name), namespace: workflow, metric: 'RunsFailed', agg: 'Total', op: 'GreaterThan', threshold: 0
  window: 'PT5M', every: 'PT1M', dimensions: [], actions: toPeople, enabled: true
  description: 'Workflow ${name} failed. Check its run history and handle the incident manually.'
}), empty(notifierName) ? [] : [{
  // ActionsFailed, not RunsFailed: a failed webhook POST leaves the run Succeeded (it must keep the Slack thread output).
  name: 'img-hb-${notifierName}', severity: 1, scope: resourceId('Microsoft.Logic/workflows', notifierName), namespace: workflow, metric: 'ActionsFailed', agg: 'Total', op: 'GreaterThan', threshold: 0
  window: 'PT5M', every: 'PT1M', dimensions: [], actions: toPeople, enabled: true
  description: 'A Slack or webhook report, or the thread lookup, failed. The case is not affected; check the Notifier run history.'
}])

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

// Anonymous availability test (HTTP 401 expected) failing from two or more of its five locations.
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
      failedLocationCount: 2 // CUSTOMIZE: locations that must fail together (of the five in endpoint.bicep)
    }
    actions: contains(onCallSignals, 'reach') ? toBoth : toOpener
  }
}]

// CUSTOMIZE: the latency rule query. It reads the Foundry RequestResponse diagnostic log (account-access.bicep).
// Server-side latency from Foundry diagnostic logs (Log Analytics). Only HTTP 200 counts, so fast error responses
// cannot pull p95 down. Filtered to the model deployment like the metric rules (properties_s.modelDeploymentName). Logs arrive later than metrics (usually 1-3 minutes), so these alert 1-2 minutes after the
// metric rules.
var logDeployment = 'tostring(parse_json(properties_s).modelDeploymentName) == "${deploymentName}"'
var logRules = flatten(map(range(0, length(regionKeys)), i => [
  {
    name: 'img-latency-${regionKeys[i]}', severity: 1, limitMs: thresholds.logP95Ms, account: accountIds[i], signal: 'latency'
    description: 'Foundry server-side p95 latency above the Sev B limit with at least two requests over it in 5 minutes, from diagnostic logs. One slow request at low traffic is not enough. Alone it is Sev B; with 429 or an availability signal it is Sev A.'
  }
  {
    name: 'img-latcrit-${regionKeys[i]}', severity: 0, limitMs: thresholds.logP95CritMs, account: accountIds[i], signal: 'latcrit'
    description: 'Foundry server-side p95 latency above the Sev A limit with at least two requests over it in 5 minutes. Sev A on its own.'
  }
]))

resource latencyRules 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [for r in logRules: {
  name: r.name
  location: location
  tags: tags
  properties: {
    displayName: r.name
    description: r.description
    severity: r.severity
    enabled: true
    scopes: [workspaceId]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    skipQueryValidation: true
    criteria: {
      allOf: [{
        // p95 above the limit AND at least slowRequests requests over it: one slow request at low traffic is not an incident.
        query: 'AzureDiagnostics | where _ResourceId =~ "${r.account}" and Category == "RequestResponse" and ResultSignature == "200" and ${logDeployment} | summarize p95 = percentile(DurationMs, 95), slow = countif(DurationMs > ${r.limitMs}) | where p95 > ${r.limitMs} and slow >= ${thresholds.slowRequests}'
        timeAggregation: 'Count'
        operator: 'GreaterThan'
        threshold: 0
        failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
      }]
    }
    actions: { actionGroups: contains(onCallSignals, r.signal) ? [notify.id, opener.id] : [opener.id] }
  }
}]

// Rate (%) rules. Same evidence groups as the count rules they replace, under their own names. Both kinds always exist
// and useRateAlerts only switches which ones are enabled, so turning it on or off never leaves a stale rule running:
//   img-5xxrate-<r>      platform   5xx share above errorRatePercent
//   img-429rate-<r>      quota      429 share above throttleRatePercent
//   img-429critrate-<r>  quotaCrit  429 share above throttleCritRatePercent
// Each needs at least minRequests requests in the 5-minute window, so a handful of requests at night cannot alert.
// Diagnostic logs arrive 1-3 minutes after metrics: these alert later than the count rules did.
// CUSTOMIZE: rates and minimum volume through rateThresholdOverrides in the config file.
var rateBase = 'AzureDiagnostics | where Category == "RequestResponse" and ${logDeployment}'
var rateRules = flatten(map(range(0, length(regionKeys)), i => [
  {
    name: 'img-5xxrate-${regionKeys[i]}', severity: 1, actionGroups: contains(onCallSignals, '5xxrate') ? [notify.id, opener.id] : [opener.id]
    description: 'Foundry HTTP 5xx above ${rateThresholds.errorRatePercent}% of at least ${rateThresholds.minRequests} requests in 5 minutes, from diagnostic logs. Sev B alone.'
    query: '${rateBase} and _ResourceId =~ "${accountIds[i]}" | summarize total = count(), bad = countif(toint(ResultSignature) between (500 .. 599)) | where total >= ${rateThresholds.minRequests} and 100.0 * bad / total > ${rateThresholds.errorRatePercent}'
  }
  {
    name: 'img-429rate-${regionKeys[i]}', severity: 1, actionGroups: contains(onCallSignals, '429rate') ? [notify.id, opener.id] : [opener.id]
    description: 'Foundry HTTP 429 above ${rateThresholds.throttleRatePercent}% of at least ${rateThresholds.minRequests} requests in 5 minutes. Sev B alone; with latency or an availability signal Sev A.'
    query: '${rateBase} and _ResourceId =~ "${accountIds[i]}" | summarize total = count(), bad = countif(ResultSignature == "429") | where total >= ${rateThresholds.minRequests} and 100.0 * bad / total > ${rateThresholds.throttleRatePercent}'
  }
  {
    name: 'img-429critrate-${regionKeys[i]}', severity: 0, actionGroups: contains(onCallSignals, '429critrate') ? [notify.id, opener.id] : [opener.id]
    description: 'Foundry HTTP 429 above ${rateThresholds.throttleCritRatePercent}% of at least ${rateThresholds.minRequests} requests in 5 minutes. Sev A on its own.'
    query: '${rateBase} and _ResourceId =~ "${accountIds[i]}" | summarize total = count(), bad = countif(ResultSignature == "429") | where total >= ${rateThresholds.minRequests} and 100.0 * bad / total > ${rateThresholds.throttleCritRatePercent}'
  }
]))

resource rateQueryRules 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [for r in rateRules: {
  name: r.name
  location: location
  tags: tags
  properties: {
    displayName: r.name
    description: r.description
    severity: r.severity
    enabled: useRateAlerts
    scopes: [workspaceId]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    skipQueryValidation: true
    criteria: {
      allOf: [{
        query: r.query
        timeAggregation: 'Count'
        operator: 'GreaterThan'
        threshold: 0
        failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
      }]
    }
    actions: { actionGroups: r.actionGroups }
  }
}]
