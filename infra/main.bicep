metadata description = 'Galaxy Image incident response: Foundry endpoints, probes, alerts and Case Opener options 1-3.'

@description('Home region for monitoring and Case Opener.')
param location string = 'eastus2'

@description('Foundry endpoints. probeFrom is a different region so that a regional outage cannot silence its own probe.')
param regions array = [
  { key: 'us', location: 'eastus2', probeFrom: 'swedencentral' }
  { key: 'eu', location: 'swedencentral', probeFrom: 'eastus2' }
]

param modelName string = 'gpt-image-2.5-flare'
param modelVersion string = '2026-09-08'
param capacity int = 1
param deploymentName string = 'galaxy-image'

@description('Response options to run side by side. Use a single option in production.')
param options array = [2]

@description('Seconds after the alert fires before the rules decide without the agent. Option 1 uses this only for follow-up advice.')
param sevAWindowSec object = { '1': 600, '2': 300, '3': 900 }
param sevBWindowSec int = 900

@description('DRY_RUN records the decision without calling Azure Support.')
param dryRun bool = true
param dedupeMinutes int = 60

@description('The one option whose ticket workflow calls Azure Support. 0 keeps every option in DRY_RUN.')
@allowed([0, 1, 2, 3])
param liveOption int = 0

@description('Non-empty marks real tickets as tests: the title gets [TEST] and this text opens the description.')
param testNote string = ''

@secure()
@description('serviceId, problemClassificationId and contact. Required only when dryRun is false.')
param support object = {}

@description('IPv4 ranges of the ActionGroup service tag.')
param actionGroupRanges array

@description('On-call e-mail address. Empty disables e-mail.')
param notifyEmail string = ''

@description('Data-plane endpoint of the SRE Agent. Empty means no agent: every option falls back to its deadline.')
param sreAgentName string = ''

param probeEnabled bool = true
param probeIntervalMinutes int = 5

@description('Break one probe on purpose by pointing it at a host that does not exist.')
@allowed(['', 'us', 'eu'])
param brokenProbe string = ''

@description('Create disabled drill rules.')
param includeDrills bool = false

@description('Lab only: existing workflows that receive the same alerts as the options, for comparison.')
param extraOpenerNames array = []

param thresholds object = {
  serverErrors: 2
  availabilityPercent: 95
  throttled: 5
  probeSeconds: 60
  logP95Ms: 60000
}

var suffix = uniqueString(resourceGroup().id)
var tags = { workload: 'galaxy-image', managedBy: 'sec-galaxy-image-agent' }

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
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
  properties: { Application_Type: 'web', WorkspaceResourceId: law.id }
}

module endpoints 'modules/endpoint.bicep' = [for r in regions: {
  name: 'endpoint-${r.key}'
  params: {
    key: r.key
    location: r.location
    probeFrom: r.probeFrom
    accountName: 'aif-galaxy-${r.key}-${suffix}'
    modelName: modelName
    modelVersion: modelVersion
    capacity: capacity
    deploymentName: deploymentName
    workspaceId: law.id
    appInsightsId: appi.id
    appInsightsLocation: location
    probeEnabled: probeEnabled
    probeIntervalMinutes: probeIntervalMinutes
    probeBroken: brokenProbe == r.key
    tags: tags
  }
}]

var kinds = [
  { prefix: 'img-probe', group: 'probe' }
  { prefix: 'img-reach', group: 'reach' }
  { prefix: 'img-5xx', group: 'platform' }
  { prefix: 'img-avr', group: 'platform' }
  { prefix: 'img-dur', group: 'latency' }
  { prefix: 'img-latency', group: 'latency' }
  { prefix: 'img-429', group: 'quota' }
  { prefix: 'img-smoke-platform', group: 'platform' }
  { prefix: 'img-drill-platform', group: 'platform' }
  { prefix: 'img-drill-latency', group: 'latency' }
]
var signalList = flatten(map(range(0, length(regions)), i => map(kinds, k => {
  rule: '${k.prefix}-${regions[i].key}'
  value: {
    region: regions[i].key
    group: k.group
    resourceId: resourceId('Microsoft.CognitiveServices/accounts', 'aif-galaxy-${regions[i].key}-${suffix}')
  }
})))
var signals = toObject(signalList, s => s.rule, s => s.value)

module openers 'modules/case-opener.bicep' = [for o in options: {
  name: 'case-opener-${o}'
  params: {
    option: o
    location: location
    signals: signals
    sevAWindowSec: sevAWindowSec[string(o)]
    sevBWindowSec: sevBWindowSec
    dryRun: dryRun && o != liveOption
    dedupeMinutes: dedupeMinutes
    testNote: testNote
    support: support
    actionGroupRanges: actionGroupRanges
    sreAgentName: sreAgentName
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
    extraOpenerNames: extraOpenerNames
    appInsightsId: appi.id
    workspaceId: law.id
    deploymentName: deploymentName
    notifyEmail: notifyEmail
    includeDrills: includeDrills
    probeEnabled: probeEnabled
    thresholds: thresholds
    tags: tags
  }
}

output accountNames array = [for (r, i) in regions: endpoints[i].outputs.accountName]
output endpoints array = [for (r, i) in regions: endpoints[i].outputs.endpoint]
output signals object = signals
output ticketPrincipals array = [for (o, i) in options: { option: o, principalId: openers[i].outputs.ticketPrincipalId }]
