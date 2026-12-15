metadata description = 'Lab only: the Case Opener from the design document, fed by the same alerts as options 1-3.'

// case-opener.json is the document version unchanged. The variables below replace only what the lab cannot provide:
// the Teams webhook, the Support name check (no Support role in the lab) and the subscription-wide alert query.
param actionGroupRanges array
param signals object
param agentWindowSec int = 150
param sevBDelaySec int = 480
param location string = resourceGroup().location

var monitoringReader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
var source = loadJsonContent('case-opener.json')
var listUri = replace(source.actions.List_alerts.inputs.uri, 'monitorCondition=Fired', 'monitorCondition=Fired&targetResourceGroup=${resourceGroup().name}')

// The document counts rule kinds, not evidence groups.
var documentKinds = { probe: 'availability', reach: 'availability', latency: 'latency', latencyCrit: 'latency', quota: 'quota', quotaCrit: 'quota' }
var documentSignals = toObject(items(signals), s => s.key, s => {
  region: s.value.region
  kind: s.value.group == 'platform' ? (startsWith(s.key, 'img-avr') ? 'foundry_availability' : 'foundry_5xx') : documentKinds[s.value.group]
})

var definition = shallowMerge([
  source
  {
    actions: shallowMerge([
      source.actions
      {
        List_alerts: union(source.actions.List_alerts, { inputs: { uri: listUri } })
        Recheck_alerts: union(source.actions.Recheck_alerts, { inputs: { uri: listUri } })
        Check_name: { type: 'Compose', inputs: { nameAvailable: true }, runAfter: source.actions.Check_name.runAfter }
        Stop_if_open: union(source.actions.Stop_if_open, { expression: { and: [{ equals: ['@outputs(\'Check_name\')?[\'nameAvailable\']', false] }] } })
        Broadcast: { type: 'Compose', inputs: 'broadcast', runAfter: source.actions.Broadcast.runAfter }
        Open_if_needed: shallowMerge([
          source.actions.Open_if_needed
          {
            actions: { Create_ticket: { type: 'Compose', inputs: source.actions.Open_if_needed.actions.Create_ticket.inputs.body, runAfter: {} } }
            else: { actions: { Agent_closed: { type: 'Compose', inputs: 'closed', runAfter: {} } } }
          }
        ])
      }
    ])
  }
])

resource opener 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-html-baseline'
  location: location
  tags: { workload: 'galaxy-image', purpose: 'design-document-baseline' }
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    accessControl: { triggers: { allowedCallerIpAddresses: map(actionGroupRanges, r => { addressRange: r }) } }
    definition: definition
    parameters: {
      subscriptionId: { value: subscription().subscriptionId }
      signals: { value: documentSignals }
      agentWindowSec: { value: agentWindowSec }
      sevBDelaySec: { value: sevBDelaySec }
      teamsWebhook: { value: 'https://unused.invalid' }
      createTicketWorkflowId: { value: 'unused' }
    }
  }
}

resource access 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, opener.id, monitoringReader)
  properties: { roleDefinitionId: monitoringReader, principalId: opener.identity.principalId, principalType: 'ServicePrincipal' }
}

output name string = opener.name
