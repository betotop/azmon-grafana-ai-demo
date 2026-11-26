// Azure Managed Grafana (Standard) wired to the Azure Monitor workspace.
// Every instance also exposes a built-in remote MCP server at <endpoint>/api/azure-mcp.
@minLength(2)
@maxLength(23)
param name string
param location string
param tags object
param grafanaMajorVersion string
param monitorWorkspaceName string
param logAnalyticsId string
param deployerPrincipalId string
param deployerPrincipalType string

var monitoringReaderRoleId = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
var monitoringDataReaderRoleId = 'b0d8363b-8ddd-447d-831f-62ca05bff136'
var grafanaAdminRoleId = '22926164-76b3-42b3-bc55-97df8dab3e41'

resource monitorWorkspace 'Microsoft.Monitor/accounts@2023-04-03' existing = {
  name: monitorWorkspaceName
}

resource grafana 'Microsoft.Dashboard/grafana@2025-08-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    grafanaMajorVersion: grafanaMajorVersion
    publicNetworkAccess: 'Enabled'
    zoneRedundancy: 'Disabled'
    deterministicOutboundIP: 'Disabled'
    // Lets you create Grafana service accounts (tokens for unattended MCP clients).
    apiKey: 'Enabled'
    grafanaIntegrations: {
      azureMonitorWorkspaceIntegrations: [
        {
          azureMonitorWorkspaceResourceId: monitorWorkspace.id
        }
      ]
    }
  }
}

// Grafana reads logs, metrics, alerts and Resource Graph data of this resource group only.
resource grafanaMonitoringReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, grafana.id, monitoringReaderRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringReaderRoleId)
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Grafana runs PromQL against the Azure Monitor workspace.
resource grafanaDataReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: monitorWorkspace
  name: guid(monitorWorkspace.id, grafana.id, monitoringDataReaderRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringDataReaderRoleId)
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource deployerGrafanaAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(deployerPrincipalId)) {
  scope: grafana
  name: guid(grafana.id, deployerPrincipalId, grafanaAdminRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', grafanaAdminRoleId)
    principalId: deployerPrincipalId
    principalType: deployerPrincipalType
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: grafana
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

output id string = grafana.id
output name string = grafana.name
output endpoint string = grafana.properties.endpoint
