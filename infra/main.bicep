// Galaxy Image incident response: Foundry endpoints, signals, alert rules and the Case Opener.
//
// Flow: alert rule -> Action Group -> Case Opener (Logic App) decides Sev A/B/C -> Ticket (Logic App) -> Azure Support.
//       The same alert also reaches Azure SRE Agent (scripts/deploy-sre-agent.ps1). In option 1 the case opens at once
//       and the Case Opener applies the agent's verdict to it afterwards.
//
// Layout
//   modules/endpoint.bicep     one Foundry account per region, its diagnostic logs, probe and availability test
//   modules/alerts.bicep       Action Groups and every alert rule (rule names are the contract with the Case Opener)
//   modules/case-opener.bicep  one response option: Case Opener + Ticket workflows and their role assignments
//   modules/notifier.bicep     case reports to Slack and text webhooks
//
// Production: deploy through scripts/deploy.ps1. The thresholds below are SAMPLES from the lab; set them from the
// customer's own Sev definitions and traffic baseline (README, section 5).
//
// Forking this repository: every place a customer is expected to change is marked "CUSTOMIZE:".
// List them with  grep -rn "CUSTOMIZE:" .  and read docs/customization.md for the order to change them in.
// Prefer a config file (config/production.sample.json) over editing defaults here, so upstream changes merge cleanly.
metadata description = 'Galaxy Image incident response: Foundry endpoints, signals, alert rules and the Case Opener.'

// ---------------------------------------------------------------------------------------------------------------
// Endpoints
// ---------------------------------------------------------------------------------------------------------------

@description('Home region for monitoring, Log Analytics and the Case Opener.')
param location string = 'eastus2'

// CUSTOMIZE: one entry per Foundry region. In production set accountId to the customer's existing account.
@description('''Foundry endpoints, one entry per region:
  key         short region key used in rule names (img-429-<key>)
  location    region of the Foundry account
  probeFrom   region of the probe; a different one, so that a regional outage cannot silence its own probe
  accountId   production: resource ID of the existing Foundry account (any resource group or subscription)
  subdomain   optional: custom subdomain of that account when it differs from the account name
Without accountId (lab) a new account and model deployment are created in this resource group.''')
param regions array = [
  { key: 'us', location: 'eastus2', probeFrom: 'swedencentral' }
  { key: 'eu', location: 'swedencentral', probeFrom: 'eastus2' }
]

// CUSTOMIZE: the deployment name the application calls. Same name in every region.
@description('Model deployment that the app calls. The metric rules and (by default) the probe filter on it.')
param deploymentName string = 'galaxy-image'

@description('''Optional deployment for the probe only. At high utilization the app deployment answers 429, which the probe
counts as healthy, so it cannot see an outage behind the throttling. A small separate deployment (create it yourself,
same name in every region) keeps the probe meaningful and its requests out of the app metrics. Empty: deploymentName.''')
param probeDeploymentName string = ''

@description('Lab: model and capacity of the deployment created when a region has no accountId.')
param modelName string = 'gpt-image-2.5-flare'
param modelVersion string = '2026-09-08'
@description('Lab: Global Standard capacity of each created deployment. Quota is shared by every deployment in the subscription.')
param capacity int = 1
@description('Lab: per-region capacity override, for example { us: 3 }.')
param capacityByRegion object = {}

// CUSTOMIZE: the customer's existing workspace, so logs and log alerts stay where operations already look.
@description('Existing Log Analytics workspace for diagnostic logs and log alerts. Empty creates law-galaxy-image.')
param existingWorkspaceId string = ''

// ---------------------------------------------------------------------------------------------------------------
// Response option and timers
// ---------------------------------------------------------------------------------------------------------------

@description('Response options to deploy. Option 1 (open every Sev at once, agent advice afterwards) was chosen; run one option in production. 2 and 3 stay available for comparison.')
param options array = [1]

@description('Seconds from the alert firing until the option stops waiting for the agent on Sev A. Option 1 has already opened the case and only waits for the verdict to apply to it.')
param sevAWindowSec object = { '1': 600, '2': 300, '3': 900 }

// CUSTOMIZE: production 900 s and 60 min (config/production.sample.json). Keep dedupeMinutes * 60 above sevBWindowSec.
@description('Seconds from the alert firing until the option stops waiting for the agent on Sev B and C. Options 2 and 3 then decide by the rules; option 1 only stops waiting for the verdict.')
param sevBWindowSec int = 900

@description('Minutes in which a second signal for the same incident joins the open case instead of opening another, and in which the agent verdict can still adjust it. Keep it longer than sevBWindowSec.')
param dedupeMinutes int = 60

// ---------------------------------------------------------------------------------------------------------------
// Azure Support
// ---------------------------------------------------------------------------------------------------------------

@description('DRY_RUN records the decision in the Ticket run history without calling Azure Support.')
param dryRun bool = true

@description('The one option whose Ticket workflow calls Azure Support. 0 keeps every option in DRY_RUN.')
@allowed([0, 1, 2, 3])
param liveOption int = 0

@description('Non-empty marks real tickets as tests: the title gets [TEST] and this text opens the description.')
param testNote string = ''

@secure()
@description('serviceId, problemClassificationId and contact (support.example.json). contact.phoneNumber is required for Sev A, which opens as critical.')
param support object = {}

// ---------------------------------------------------------------------------------------------------------------
// Wiring
// ---------------------------------------------------------------------------------------------------------------

@description('IPv4 ranges of the ActionGroup service tag. Only these may call the Case Opener trigger.')
param actionGroupRanges array

@description('On-call e-mail address (one). Kept for the -NotifyEmail switch; onCall below takes several people.')
param notifyEmail string = ''

// CUSTOMIZE: on-call people (Action Group ag-img-notify). Put them in the config file so every redeploy keeps them.
// Which alert rules reach them is listed in docs/deployment-guide.md (section 4) and set in modules/alerts.bicep.
@secure()
@description('On-call receivers: { emails: [..], sms: [{ countryCode, phoneNumber }], voice: [{ countryCode, phoneNumber }] }.')
param onCall object = {}

// CUSTOMIZE: case reports (modules/notifier.bicep). The token, webhook URLs and e-mail addresses come from notify.local.json.
@description('Slack channel ID for case reports (first report in the channel, later ones in its thread). Empty: no Slack.')
param slackChannel string = ''

@secure()
@description('slackBotToken, optional slackApi { base, queries, authHeader } (lab mock only), webhooks (text webhooks such as Google Chat) and emails (report recipients). notify.example.json.')
param notify object = {}

@description('E-mail case reports through an Office 365 Outlook connection (authorize it once after the first deployment). Recipients: notify.emails. deploy.ps1 turns this on when notify.local.json lists emails.')
param emailReports bool = false

@description('Name of the Azure SRE Agent in this resource group. Empty means no agent: every option falls back to its deadline.')
param sreAgentName string = ''

// ---------------------------------------------------------------------------------------------------------------
// Probe and lab switches
// ---------------------------------------------------------------------------------------------------------------

@description('The authenticated probe creates one real image per run in each region.')
param probeEnabled bool = true
param probeIntervalMinutes int = 5

@description('Lab: break one probe on purpose by pointing it at a host that does not exist.')
@allowed(['', 'us', 'eu'])
param brokenProbe string = ''

@description('Lab: create the drill and smoke rules (img-drill-*, img-smoke-*). Leave false in production.')
param includeDrills bool = false

@description('Lab: existing workflows that receive the same alerts as the options, for comparison.')
param extraOpenerNames array = []

// ---------------------------------------------------------------------------------------------------------------
// CUSTOMIZE: alert criteria. Set them in config/alert-criteria.json, not here: deploy.ps1 passes that file as
// sevRules, thresholdOverrides, useRateAlerts, rateThresholdOverrides and onCallSignals, and deploy-sre-agent.ps1
// writes the same Sev table into the agent skill. The defaults below are the same SAMPLE values.
//   Sev A: 429 > throttledCrit, or latency p95 > logP95CritMs with slowRequests over it, or two signal types at once
//   Sev B: 429 > throttled, or latency p95 > logP95Ms with slowRequests over it, or 5xx > serverErrors
//   Sev C: the probe or the availability test alone
// ---------------------------------------------------------------------------------------------------------------

@description('''Evidence groups per case Sev (config/alert-criteria.json "sev"): { A: [..], B: [..], C: [..], twoSignalsMakeA }.
Groups: probe, reach, platform, latency, quota, latencyCrit, quotaCrit.''')
param sevRules object = {
  A: ['latencyCrit', 'quotaCrit']
  B: ['platform', 'latency', 'quota']
  C: ['probe', 'reach']
  twoSignalsMakeA: true
}

@description('Rule signals that also page the on-call people, for example [ \'probe\', \'429\' ] (config/alert-criteria.json "onCallSignals").')
param onCallSignals array = ['probe', 'reach', '429', '429crit', '429rate', '429critrate']

param thresholds object = {
  serverErrors: 0 // 5xx in 5 minutes above this: platform signal (Sev B alone)
  availabilityPercent: 95 // ModelAvailabilityRate below this: platform signal
  throttled: 5 // HTTP 429 in 5 minutes above this: Sev B
  throttledCrit: 10 // HTTP 429 in 5 minutes above this: Sev A
  probeSeconds: 60 // average end-to-end probe duration above this: latency signal
  logP95Ms: 10000 // server-side p95 of HTTP 200 above this: Sev B
  logP95CritMs: 15000 // server-side p95 of HTTP 200 above this: Sev A
  slowRequests: 2 // requests over the latency limit needed as well, so one slow request at low traffic does not fire
}

@description('Keys of thresholds to override, for example { throttled: 20 }.')
param thresholdOverrides object = {}
var limits = union(thresholds, thresholdOverrides)

// CUSTOMIZE: rate (%) rules for high-traffic production (alerts.bicep, img-5xxrate / img-429rate / img-429critrate).
// They replace the 5xx and 429 count rules; img-429crit stays on as a fast backstop unless keepCountCrit is false.
// Both kinds are always deployed; this switch only enables one or the other.
@description('Use 5xx and 429 shares with a minimum request count, from diagnostic logs, instead of the count rules.')
param useRateAlerts bool = false

param rateThresholds object = {
  minRequests: 20 // requests in 5 minutes needed before a share counts
  errorRatePercent: 5 // 5xx share above this: platform signal (Sev B alone)
  throttleRatePercent: 5 // 429 share above this: Sev B
  throttleCritRatePercent: 15 // 429 share above this: Sev A
  keepCountCrit: true // keep the img-429crit count rule as a backstop (metrics arrive before logs)
}

@description('Keys of rateThresholds to override, for example { minRequests: 100, throttleRatePercent: 8 }.')
param rateThresholdOverrides object = {}
var rateLimits = union(rateThresholds, rateThresholdOverrides)

var suffix = uniqueString(resourceGroup().id)
// CUSTOMIZE: tags the customer's Azure Policy requires (owner, cost center, environment).
var tags = { workload: 'galaxy-image', managedBy: 'sec-galaxy-image-agent' }

// ---------------------------------------------------------------------------------------------------------------
// Resources
// ---------------------------------------------------------------------------------------------------------------

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (empty(existingWorkspaceId)) {
  name: 'law-galaxy-image'
  location: location
  tags: tags
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource appi 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-galaxy-image'
  location: location
  tags: tags
  kind: 'web'
  properties: { Application_Type: 'web', WorkspaceResourceId: workspaceId }
}

var workspaceId = empty(existingWorkspaceId) ? law.id : existingWorkspaceId

// Foundry account of each region: the existing one in production, a new one in this resource group in the lab.
var accountIds = map(regions, r => empty(r.?accountId ?? '') ? resourceId('Microsoft.CognitiveServices/accounts', 'aif-galaxy-${r.key}-${suffix}') : r.accountId)

module endpoints 'modules/endpoint.bicep' = [for r in regions: {
  name: 'endpoint-${r.key}'
  params: {
    key: r.key
    location: r.location
    probeFrom: r.probeFrom
    existingAccountId: r.?accountId ?? ''
    existingSubdomain: r.?subdomain ?? ''
    accountName: 'aif-galaxy-${r.key}-${suffix}'
    modelName: modelName
    modelVersion: modelVersion
    capacity: capacityByRegion[?r.key] ?? capacity
    deploymentName: deploymentName
    probeDeploymentName: probeDeploymentName
    workspaceId: workspaceId
    appInsightsId: appi.id
    appInsightsLocation: location
    probeEnabled: probeEnabled
    probeIntervalMinutes: probeIntervalMinutes
    probeBroken: brokenProbe == r.key
    tags: tags
  }
}]

// Signal map: alert rule name -> { region, evidence group, Foundry account }.
// The Case Opener groups everything still firing in one region by these evidence groups to decide Sev A, B or C:
//   probe, reach                 availability evidence; alone they open Sev C
//   platform                     5xx and availability rate (one source, so they count once)
//   latency, quota               Sev B on their own
//   latencyCrit, quotaCrit       Sev A on their own; they also count as latency and quota for the two-signal rule
// CUSTOMIZE: a new rule in alerts.bicep must be added here (prefix -> group), or the Case Opener ignores it.
var kinds = [
  { prefix: 'img-probe', group: 'probe' }
  { prefix: 'img-reach', group: 'reach' }
  { prefix: 'img-5xx', group: 'platform' }
  { prefix: 'img-avr', group: 'platform' }
  { prefix: 'img-dur', group: 'latency' }
  { prefix: 'img-latency', group: 'latency' }
  { prefix: 'img-latcrit', group: 'latencyCrit' }
  { prefix: 'img-429', group: 'quota' }
  { prefix: 'img-429crit', group: 'quotaCrit' }
  // Rate rules (created only with useRateAlerts)
  { prefix: 'img-5xxrate', group: 'platform' }
  { prefix: 'img-429rate', group: 'quota' }
  { prefix: 'img-429critrate', group: 'quotaCrit' }
  // Lab drill and smoke rules (created only with includeDrills)
  { prefix: 'img-smoke-platform', group: 'platform' }
  { prefix: 'img-drill-5xx', group: 'platform' }
  { prefix: 'img-drill-platform', group: 'platform' }
  { prefix: 'img-drill-latency', group: 'latency' }
  { prefix: 'img-drill-probe', group: 'probe' }
  { prefix: 'img-drill-reach', group: 'reach' }
]
var signalList = flatten(map(range(0, length(regions)), i => map(kinds, k => {
  rule: '${k.prefix}-${regions[i].key}'
  value: {
    region: regions[i].key
    group: k.group
    resourceId: accountIds[i]
  }
})))
var signals = toObject(signalList, s => s.rule, s => s.value)

// Model facts per region for case descriptions and reports. For an existing account the model and version are the
// configured values, not read from the account.
var serviceInfo = toObject(range(0, length(regions)), i => regions[i].key, i => {
  location: regions[i].location
  account: last(split(accountIds[i], '/'))
  deployment: deploymentName
  model: modelName
  version: modelVersion
})

module notifier 'modules/notifier.bicep' = {
  name: 'notifier'
  params: {
    location: location
    slackChannel: slackChannel
    notify: notify
    emailReports: emailReports
    serviceInfo: serviceInfo
    testNote: testNote
    workspaceId: workspaceId
    tags: tags
  }
}

module openers 'modules/case-opener.bicep' = [for o in options: {
  name: 'case-opener-${o}'
  params: {
    option: o
    location: location
    signals: signals
    sevRules: sevRules
    sevAWindowSec: sevAWindowSec[string(o)]
    sevBWindowSec: sevBWindowSec
    dryRun: dryRun && o != liveOption
    dedupeMinutes: dedupeMinutes
    testNote: testNote
    support: support
    actionGroupRanges: actionGroupRanges
    sreAgentName: sreAgentName
    workspaceId: workspaceId
    notifierId: notifier.outputs.notifierId
    serviceInfo: serviceInfo
    tags: tags
  }
}]

module alerts 'modules/alerts.bicep' = {
  name: 'alerts'
  params: {
    location: location
    regionKeys: map(regions, r => r.key)
    accountIds: [for (r, i) in regions: endpoints[i].outputs.accountId]
    probeIds: [for (r, i) in regions: endpoints[i].outputs.probeId]
    webtestIds: [for (r, i) in regions: endpoints[i].outputs.webtestId]
    openerNames: [for (o, i) in options: openers[i].outputs.openerName]
    ticketNames: [for (o, i) in options: openers[i].outputs.ticketName]
    notifierName: notifier.outputs.notifierName
    extraOpenerNames: extraOpenerNames
    appInsightsId: appi.id
    workspaceId: workspaceId
    deploymentName: deploymentName
    notifyEmail: notifyEmail
    onCall: onCall
    includeDrills: includeDrills
    probeEnabled: probeEnabled
    onCallSignals: onCallSignals
    thresholds: limits
    useRateAlerts: useRateAlerts
    rateThresholds: rateLimits
    tags: tags
  }
}

output accountNames array = [for (r, i) in regions: endpoints[i].outputs.accountName]
output endpoints array = [for (r, i) in regions: endpoints[i].outputs.endpoint]
output signals object = signals
@description('Ticket workflow identities. deploy.ps1 grants the live one Support Request Contributor on the subscription.')
output ticketPrincipals array = [for (o, i) in options: { option: o, principalId: openers[i].outputs.ticketPrincipalId }]
