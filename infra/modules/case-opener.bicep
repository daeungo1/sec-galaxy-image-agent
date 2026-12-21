// One response option = two Logic Apps (Consumption).
//
//   la-img-opener-opt<N>  Case Opener. Called by the Action Group for every alert. Decides Sev A/B/C from everything
//                         still firing in the region, waits for the SRE Agent verdict as the option says (option 1: after
//                         opening the case), and asks the Ticket workflow to open or adjust the case. Runs in parallel, one run per alert.
//   la-img-ticket-opt<N>  Ticket. One run at a time, so two alerts of one incident cannot open two cases. Its own run
//                         history is the dedupe ledger, kept per region (case:<region>:<sev>:<case name>). Calls the
//                         Azure Support API unless dryRun, then hands the decision to the Notifier (notifier.bicep).
//
// CUSTOMIZE: the workflow names la-img-opener-opt<N> / la-img-ticket-opt<N> also appear in the self-check rules
// (alerts.bicep) and in tests/drill.py. Rename them in all three places, or keep them.
//
// Identities and roles (all system-assigned, least privilege):
//   Ticket  Reader on itself (reads its run history)                  this template
//           Support Request Contributor on the subscription           scripts/deploy.ps1 (subscription scope)
//   Opener  Monitoring Reader on the resource group (lists alerts)    this template
//           Monitoring Contributor on the resource group (closes resolved alerts)
//           SRE Agent reader on the agent (reads verdicts)            this template, only with an agent
metadata description = 'One response option: the Case Opener decides, the ticket workflow serializes and deduplicates.'

@allowed([1, 2, 3])
param option int
param location string
param signals object
@description('Evidence groups per case Sev: { A, B, C, twoSignalsMakeA } (config/alert-criteria.json).')
param sevRules object
param sevAWindowSec int
param sevBWindowSec int
@description('true: record the decision only. false: call Azure Support.')
param dryRun bool
param dedupeMinutes int
param testNote string
@secure()
param support object
param actionGroupRanges array
param sreAgentName string
@description('Log Analytics workspace that keeps the run history of both workflows (audit trail of every decision).')
param workspaceId string
@description('Notifier workflow that the Ticket workflow calls after each decision (notifier.bicep).')
param notifierId string
@description('Per region key: location, account, deployment, model, version. Opens the case description.')
param serviceInfo object
param tags object

var arm = environment().resourceManager
var monitoringReader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
var monitoringContributor = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '749f88d5-cbae-40b8-bcfc-e573ddc772fa')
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
    // The Notifier ID is substituted into the definition so the Ticket workflow can call it as a child workflow.
    definition: json(replace(loadTextContent('../../logicapp/case-ticket.json'), '__NOTIFIER_WORKFLOW_ID__', notifierId))
    parameters: {
      arm: { value: arm }
      selfId: { value: resourceId('Microsoft.Logic/workflows', 'la-img-ticket-opt${option}') }
      supportScope: { value: subscription().id }
      service: { value: 'galaxy-image' } // CUSTOMIZE: case name prefix, <service>-<region>-<yyyyMMddHHmmss>
      dryRun: { value: dryRun }
      dedupeMinutes: { value: dedupeMinutes }
      testNote: { value: testNote }
      support: { value: support }
      serviceInfo: { value: serviceInfo }
    }
  }
}

// The Ticket workflow reads its own run history to find a case already open for the incident.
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
    // Only Azure Monitor Action Groups may call the trigger.
    accessControl: { triggers: { allowedCallerIpAddresses: map(actionGroupRanges, r => { addressRange: r }) } }
    // The Ticket workflow ID is substituted into the definition so the opener can call it as a child workflow.
    definition: json(replace(loadTextContent('../../logicapp/case-opener.json'), '__TICKET_WORKFLOW_ID__', ticket.id))
    parameters: {
      arm: { value: arm }
      alertsScope: { value: '${arm}${substring(subscription().id, 1)}/providers/Microsoft.AlertsManagement/alerts' }
      groupName: { value: resourceGroup().name }
      signals: { value: signals }
      sevRules: { value: sevRules }
      option: { value: option }
      sevAWindowSec: { value: sevAWindowSec }
      sevBWindowSec: { value: sevBWindowSec }
      sreThreadsUrl: { value: hasAgent ? uri(agent!.properties.agentEndpoint, '/api/v1/threads') : '' }
    }
  }
}

// Lists every alert still firing in the resource group to correlate signals of one region.
resource openerReadsAlerts 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, opener.id, monitoringReader)
  properties: {
    roleDefinitionId: monitoringReader
    principalId: opener.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

@description('Closes alerts once they resolve, so that Azure SRE Agent investigates the next firing of the same rule afresh.')
resource openerClosesAlerts 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, opener.id, monitoringContributor)
  properties: {
    roleDefinitionId: monitoringContributor
    principalId: opener.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Reads SRE Agent threads to find the verdict line (GALAXY_VERDICT_V1) for this alert.
resource openerReadsAgent 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasAgent) {
  name: guid(agent.id, opener.id, sreReader)
  scope: agent
  properties: {
    roleDefinitionId: sreReader
    principalId: opener.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Run history in Log Analytics: who decided what and when, kept beyond the Logic Apps run retention.
resource openerRunLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'to-law'
  scope: opener
  properties: { workspaceId: workspaceId, logs: [{ category: 'WorkflowRuntime', enabled: true }] }
}

resource ticketRunLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'to-law'
  scope: ticket
  properties: { workspaceId: workspaceId, logs: [{ category: 'WorkflowRuntime', enabled: true }] }
}

output openerName string = opener.name
output ticketName string = ticket.name
output ticketPrincipalId string = ticket.identity.principalId
