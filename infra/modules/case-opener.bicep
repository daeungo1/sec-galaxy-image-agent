metadata description = 'One response option: the Case Opener decides, the ticket workflow serializes and deduplicates.'

@allowed([1, 2, 3])
param option int
param location string
param signals object
param sevAWindowSec int
param sevBWindowSec int
param dryRun bool
param dedupeMinutes int
param testNote string
@secure()
param support object
param actionGroupRanges array
param sreAgentName string
param tags object

var arm = environment().resourceManager
var monitoringReader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
var reader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'acdd72a7-3385-48ef-bd42-f606fba81ae7')
var sreReader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a4b156ac-253f-4a1a-9851-96d62b71b047')
var hasAgent = !empty(sreAgentName)

resource agent 'Microsoft.App/agents@2025-05-01-preview' existing = if (hasAgent) {
  name: hasAgent ? sreAgentName : 'none'
}

resource ticket 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-ticket-opt${option}'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    // Only other Logic Apps can call this workflow.
    accessControl: { triggers: { allowedCallerIpAddresses: [] } }
    definition: loadJsonContent('../../logicapp/case-ticket.json')
    parameters: {
      arm: { value: arm }
      selfId: { value: resourceId('Microsoft.Logic/workflows', 'la-img-ticket-opt${option}') }
      supportScope: { value: subscription().id }
      service: { value: 'galaxy-image' }
      dryRun: { value: dryRun }
      dedupeMinutes: { value: dedupeMinutes }
      testNote: { value: testNote }
      support: { value: support }
    }
  }
}

resource ticketReadsLedger 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(ticket.id, 'ledger', reader)
  scope: ticket
  properties: {
    roleDefinitionId: reader
    principalId: ticket.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource opener 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-opener-opt${option}'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    accessControl: { triggers: { allowedCallerIpAddresses: map(actionGroupRanges, r => { addressRange: r }) } }
    definition: json(replace(loadTextContent('../../logicapp/case-opener.json'), '__TICKET_WORKFLOW_ID__', ticket.id))
    parameters: {
      arm: { value: arm }
      alertsScope: { value: '${arm}${substring(subscription().id, 1)}/providers/Microsoft.AlertsManagement/alerts' }
      groupName: { value: resourceGroup().name }
      signals: { value: signals }
      option: { value: option }
      sevAWindowSec: { value: sevAWindowSec }
      sevBWindowSec: { value: sevBWindowSec }
      sreThreadsUrl: { value: hasAgent ? uri(agent!.properties.agentEndpoint, '/api/v1/threads') : '' }
    }
  }
}

resource openerReadsAlerts 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, opener.id, monitoringReader)
  properties: {
    roleDefinitionId: monitoringReader
    principalId: opener.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource openerReadsAgent 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasAgent) {
  name: guid(agent.id, opener.id, sreReader)
  scope: agent
  properties: {
    roleDefinitionId: sreReader
    principalId: opener.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output openerName string = opener.name
output ticketName string = ticket.name
output ticketPrincipalId string = ticket.identity.principalId
