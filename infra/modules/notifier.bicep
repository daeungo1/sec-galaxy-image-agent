// Notifier: reports every case decision to Slack and to text webhooks (for example a Google Chat space).
//
//   la-img-notify          Called by each Ticket workflow after a decision (opened, escalated, downgraded, reviewed,
//                          and "confirmed" when the agent keeps the Sev). Answers at once, then reports. One at a time.
//   office365-img-notify   Office 365 Outlook API connection for e-mail reports (only with emailReports). Someone with
//                          a mailbox authorizes it once in the portal (API connection > Edit API connection >
//                          Authorize); mails are then sent from that mailbox. CUSTOMIZE: use a shared or service mailbox.
//
// Case-to-thread map: the Notifier's own run history, like the Ticket ledger. Each run is tracked by the case name and
// returns the Slack thread ts as its output, so the next report of the case finds the thread. No storage account: an
// Azure Policy that closes storage to public networks (common in enterprise subscriptions) would block a Consumption
// Logic App from reaching it.
//
// The Notifier never changes a case. A failed report fails its own run, which the img-hb-la-img-notify self-check
// reports to people; the Ticket workflow and its dedupe ledger are not affected.
//
// Identity and roles: Reader on itself (reads its run history). This template.
// Why the Outlook connector for e-mail: Azure Communication Services Email is retiring (no Email on resources created
// after 2026-10-23), and Microsoft Graph sendMail needs a tenant-wide application permission.
//
// Slack bot: slack/app-manifest.json, setup steps in docs/slack-setup.md. One scope, chat:write.
//
// CUSTOMIZE: report text lives in logicapp/notifier.json (Headline, Details). A Slack receiver for thread mentions
// (comment, Sev change) is the next stage; the message metadata (event_type galaxy_case) already names the case.
metadata description = 'Case reports to Slack and text webhooks; its run history maps a case to its Slack thread.'

param location string
@description('Slack channel ID (for example C0123456789). Empty: no Slack.')
param slackChannel string
@secure()
@description('slackBotToken, optional slackApi { base, queries, authHeader } (lab mock only) and webhooks. From notify.local.json, never committed.')
param notify object
@description('Per region key: location, account, deployment, model, version.')
param serviceInfo object
@description('Create the Office 365 Outlook connection for e-mail reports. Recipients come from notify.emails.')
param emailReports bool = false
param testNote string
param workspaceId string
param tags object

var name = 'la-img-notify'
var arm = environment().resourceManager
var office365Api = subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'office365')

resource office365 'Microsoft.Web/connections@2016-06-01' = if (emailReports) {
  name: 'office365-img-notify'
  location: location
  tags: tags
  properties: {
    displayName: 'Galaxy Image case reports'
    api: { id: office365Api }
  }
}
var reader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'acdd72a7-3385-48ef-bd42-f606fba81ae7')

resource notifier 'Microsoft.Logic/workflows@2019-05-01' = {
  name: name
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    // Only other Logic Apps (the Ticket workflows) can call this workflow.
    accessControl: { triggers: { allowedCallerIpAddresses: [] } }
    definition: loadJsonContent('../../logicapp/notifier.json')
    parameters: {
      arm: { value: arm }
      selfId: { value: resourceId('Microsoft.Logic/workflows', name) }
      slackChannel: { value: slackChannel }
      notify: { value: notify }
      serviceInfo: { value: serviceInfo }
      testNote: { value: testNote }
      '$connections': {
        value: emailReports ? { office365: { connectionId: office365.id, connectionName: office365.name, id: office365Api } } : {}
      }
    }
  }
}

// The Notifier reads its own run history to find the Slack thread of a case.
resource notifierReadsRuns 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(notifier.id, 'threads', reader)
  scope: notifier
  properties: {
    roleDefinitionId: reader
    principalId: notifier.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource notifierRunLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'to-law'
  scope: notifier
  properties: { workspaceId: workspaceId, logs: [{ category: 'WorkflowRuntime', enabled: true }] }
}

output notifierId string = notifier.id
output notifierName string = notifier.name
output emailConnectionName string = emailReports ? office365.name : ''
