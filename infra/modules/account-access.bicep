// What the monitoring stack needs on a Foundry account, deployed to the account's own resource group.
// The account may live in another resource group or subscription (the customer's production account), and these
// extension resources must be deployed where the account is.
//
//   diagnostic setting  RequestResponse and Audit logs to the monitoring workspace (latency rules, human RCA)
//   role assignment     Cognitive Services OpenAI User for the probe's managed identity (real image requests)
metadata description = 'Diagnostic setting and probe access on one Foundry account, in the account resource group.'

param accountName string
param workspaceId string
@description('Principal ID of the probe Logic App. Empty skips the role assignment.')
param probePrincipalId string
@description('Resource ID of the probe Logic App, used only to name the role assignment.')
param probeId string

var openAiUser = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: accountName
}

resource logs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'to-law'
  scope: account
  properties: {
    workspaceId: workspaceId
    logs: [
      { category: 'RequestResponse', enabled: true }
      { category: 'Audit', enabled: true }
    ]
  }
}

resource probeAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(probePrincipalId)) {
  name: guid(account.id, probeId, openAiUser)
  scope: account
  properties: {
    roleDefinitionId: openAiUser
    principalId: probePrincipalId
    principalType: 'ServicePrincipal'
  }
}
