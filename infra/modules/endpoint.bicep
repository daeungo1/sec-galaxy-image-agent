metadata description = 'One Foundry endpoint with its diagnostic logs, authenticated probe and anonymous reachability test.'

param key string
param location string
param probeFrom string
param accountName string
param modelName string
param modelVersion string
param capacity int
param deploymentName string
param workspaceId string
param appInsightsId string
param appInsightsLocation string
param probeEnabled bool
param probeIntervalMinutes int
param probeBroken bool
param tags object

var openAiUser = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: accountName
  location: location
  tags: tags
  kind: 'AIServices'
  identity: { type: 'SystemAssigned' }
  sku: { name: 'S0' }
  properties: {
    customSubDomainName: accountName
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

resource model 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: account
  name: deploymentName
  sku: { name: 'GlobalStandard', capacity: capacity }
  properties: {
    model: { format: 'OpenAI', name: modelName, version: modelVersion }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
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

resource probe 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-probe-${key}'
  location: probeFrom
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: probeEnabled ? 'Enabled' : 'Disabled'
    definition: loadJsonContent('../../logicapp/probe.json')
    parameters: {
      endpoint: { value: 'https://${accountName}.openai.azure.com/' }
      model: { value: probeBroken ? 'drill-missing-deployment' : deploymentName }
      intervalMinutes: { value: probeIntervalMinutes }
    }
  }
  dependsOn: [model]
}

resource probeAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(account.id, probe.id, openAiUser)
  scope: account
  properties: {
    roleDefinitionId: openAiUser
    principalId: probe.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Anonymous POST. 401 proves DNS, TLS and the Foundry gateway from five locations without an image charge or a stored key.
resource reach 'Microsoft.Insights/webtests@2022-06-15' = {
  name: 'img-reach-${key}'
  location: appInsightsLocation
  tags: union(tags, { 'hidden-link:${appInsightsId}': 'Resource' })
  kind: 'standard'
  properties: {
    SyntheticMonitorId: 'img-reach-${key}'
    Name: 'img-reach-${key}'
    Kind: 'standard'
    Enabled: true
    Frequency: 300
    Timeout: 30
    RetryEnabled: true
    Locations: map(['us-va-ash-azr', 'us-tx-sn1-azr', 'us-il-ch1-azr', 'emea-gb-db3-azr', 'emea-nl-ams-azr'], id => { Id: id })
    Request: {
      RequestUrl: 'https://${accountName}.openai.azure.com/openai/v1/images/generations'
      HttpVerb: 'POST'
      RequestBody: base64('{}')
      Headers: [{ key: 'Content-Type', value: 'application/json' }]
      ParseDependentRequests: false
    }
    ValidationRules: { ExpectedHttpStatusCode: 401, SSLCheck: false }
  }
  dependsOn: [account]
}

output accountId string = account.id
output accountName string = account.name
output endpoint string = 'https://${accountName}.openai.azure.com/'
output probeId string = probe.id
output webtestId string = reach.id
