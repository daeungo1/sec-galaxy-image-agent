// Opt-in long-term log archive: hardened Storage Account (no public access, no shared keys, TLS 1.2),
// Append Blob lifecycle delete policy, and Log Analytics Data Export rule for AzureDiagnostics.
// Note: Application Insights tables (e.g. availabilityResults, AgentAzCliExecution) are not supported by
// Log Analytics Data Export and remain bounded by workspace/App Insights retention.
metadata description = 'Opt-in long-term log archive: Storage Account, Append Blob lifecycle policy, and Log Analytics Data Export.'

param location string
param workspaceId string
param storageAccountName string
@minValue(7)
param retentionDays int = 365
param tables array = ['AzureDiagnostics']
@allowed(['Allow', 'Deny'])
param networkDefaultAction string = 'Allow'
param tags object

resource archiveStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: networkDefaultAction
    }
  }
}

resource lifecycle 'Microsoft.Storage/storageAccounts/managementPolicies@2023-05-01' = {
  parent: archiveStorage
  name: 'default'
  properties: {
    policy: {
      rules: [
        {
          name: 'delete-exported-logs-after-retention'
          enabled: true
          type: 'Lifecycle'
          definition: {
            filters: {
              blobTypes: ['appendBlob']
            }
            actions: {
              baseBlob: {
                delete: {
                  daysAfterModificationGreaterThan: retentionDays
                }
              }
            }
          }
        }
      ]
    }
  }
}

module dataExport 'log-archive-export.bicep' = {
  name: 'log-archive-export'
  scope: resourceGroup(split(workspaceId, '/')[2], split(workspaceId, '/')[4])
  params: {
    workspaceName: last(split(workspaceId, '/'))
    storageAccountId: archiveStorage.id
    tables: tables
  }
}

output storageAccountId string = archiveStorage.id
output storageAccountName string = archiveStorage.name
output dataExportId string = dataExport.outputs.dataExportId
