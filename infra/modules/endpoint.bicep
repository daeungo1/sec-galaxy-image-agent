// One Foundry endpoint and the signals around it: diagnostic logs, authenticated probe, anonymous availability test.
//
// Two ways to use it
//   Production  existingAccountId names the customer's Foundry account (any resource group or subscription).
//               Nothing on the account changes except a diagnostic setting and the probe's role (account-access.bicep).
//               The model deployment stays the customer's.
//   Lab         existingAccountId is empty: a new account and model deployment are created in this resource group.
metadata description = 'One Foundry endpoint with its diagnostic logs, authenticated probe and anonymous reachability test.'

param key string
param location string
@description('Region of the probe. A different region, so that a regional outage cannot silence its own probe.')
param probeFrom string
@description('Resource ID of an existing Foundry account. Empty creates accountName in this resource group.')
param existingAccountId string = ''
@description('Custom subdomain of an existing account, when it differs from the account name.')
param existingSubdomain string = ''
@description('Name of the account to create (lab). Ignored with existingAccountId.')
param accountName string
param modelName string
param modelVersion string
param capacity int
@description('Model deployment that the app calls. Metric rules and (by default) the probe use it.')
param deploymentName string
@description('Optional dedicated model deployment for the authenticated probe so high PTU load (HTTP 429) cannot blind probe outage detection. Empty falls back to deploymentName.')
param probeDeploymentName string = ''
param workspaceId string
param appInsightsId string
param appInsightsLocation string
param probeEnabled bool
param probeIntervalMinutes int
param probeBroken bool
param tags object

var useExisting = !empty(existingAccountId)
var name = useExisting ? last(split(existingAccountId, '/')) : accountName
var accountId = useExisting ? existingAccountId : account.id
var host = useExisting && !empty(existingSubdomain) ? existingSubdomain : name
// CUSTOMIZE: endpoint host. With a private endpoint the public availability test (reach) cannot reach the account:
// switch it off or point it at a public health URL, and keep the probe, which runs inside Azure.
var endpoint = 'https://${host}.openai.azure.com/'
var effectiveProbeDeployment = empty(probeDeploymentName) ? deploymentName : probeDeploymentName

// Lab only: a new account with keys off (callers and the probe use Entra ID) and the image model.
resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = if (!useExisting) {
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

resource model 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = if (!useExisting) {
  parent: account
  name: deploymentName
  sku: { name: 'GlobalStandard', capacity: capacity }
  properties: {
    model: { format: 'OpenAI', name: modelName, version: modelVersion }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
}

// Authenticated probe: a real image request from the other region every probeIntervalMinutes (one image per run).
resource probe 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-probe-${key}'
  location: probeFrom
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: probeEnabled ? 'Enabled' : 'Disabled'
    definition: loadJsonContent('../../logicapp/probe.json')
    parameters: {
      endpoint: { value: probeBroken ? 'https://drill.invalid/' : endpoint }
      model: { value: effectiveProbeDeployment }
      intervalMinutes: { value: probeIntervalMinutes }
    }
  }
  dependsOn: [model]
}

// Diagnostic setting and probe role on the account, wherever the account lives.
module access 'account-access.bicep' = {
  name: 'access-${key}'
  scope: resourceGroup(split(accountId, '/')[2], split(accountId, '/')[4])
  params: {
    accountName: name
    workspaceId: workspaceId
    probePrincipalId: probe.identity.principalId
    probeId: probe.id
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
    Frequency: 300 // CUSTOMIZE: seconds between tests (each run from each location is billed)
    Timeout: 30
    RetryEnabled: true
    // CUSTOMIZE: test locations, ideally where the customer's users are. img-reach fires when 2 of them fail.
    Locations: map(['us-va-ash-azr', 'us-tx-sn1-azr', 'us-il-ch1-azr', 'emea-gb-db3-azr', 'emea-nl-ams-azr'], id => { Id: id })
    Request: {
      RequestUrl: '${endpoint}openai/v1/images/generations'
      HttpVerb: 'POST'
      RequestBody: base64('{}')
      Headers: [{ key: 'Content-Type', value: 'application/json' }]
      ParseDependentRequests: false
    }
    ValidationRules: { ExpectedHttpStatusCode: 401, SSLCheck: false }
  }
  dependsOn: [account]
}

output accountId string = accountId
output accountName string = name
output endpoint string = endpoint
output probeId string = probe.id
output webtestId string = reach.id
