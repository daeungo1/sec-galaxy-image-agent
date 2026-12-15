// Log Analytics Data Export rule deployed to the Log Analytics workspace's own resource group.
// Supports both the newly created law-galaxy-image workspace and an existing customer workspace in another RG/subscription.
metadata description = 'Log Analytics Data Export rule targeting the archive Storage Account.'

param workspaceName string
param storageAccountId string
param ruleName string = 'export-galaxy-image-archive'
param tables array = ['AzureDiagnostics']

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
}

resource dataExport 'Microsoft.OperationalInsights/workspaces/dataExports@2020-08-01' = {
  parent: workspace
  name: ruleName
  properties: {
    tableNames: tables
    destination: {
      resourceId: storageAccountId
    }
    enable: true
  }
}

output dataExportId string = dataExport.id
