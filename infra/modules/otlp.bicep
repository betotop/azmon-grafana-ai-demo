// Direct OTLP ingestion of OpenTelemetry metrics into the Azure Monitor workspace
// (queryable with PromQL from Azure Managed Grafana). No collector and no AKS needed:
// the API posts OTLP/HTTP to the data collection endpoint with a Microsoft Entra token.
param location string
param tags object
param endpointName string
param ruleName string
param appInsightsId string
param monitorWorkspaceId string
param publisherPrincipalId string

var monitoringMetricsPublisherRoleId = '3913510d-42f4-4e42-8a64-420c390055eb'
var metricsStream = 'Custom-Metrics-Otel'

resource endpoint 'Microsoft.Insights/dataCollectionEndpoints@2024-03-11' = {
  name: endpointName
  location: location
  tags: tags
  properties: {
    description: 'Data collection endpoint for OTLP metrics'
    networkAcls: {
      publicNetworkAccess: 'Enabled'
    }
  }
}

// The OTLP sections (references, otelMetrics, directDataSources) are newer than the
// published Bicep types for this API version, hence any().
resource rule 'Microsoft.Insights/dataCollectionRules@2024-03-11' = {
  name: ruleName
  location: location
  tags: tags
  properties: any({
    description: 'Routes OTLP metrics sent by the API to the Azure Monitor workspace'
    dataCollectionEndpointId: endpoint.id
    references: {
      applicationInsights: [
        {
          resourceId: appInsightsId
          name: 'applicationInsightsResource'
        }
      ]
    }
    dataSources: {
      otelMetrics: [
        {
          streams: [
            metricsStream
          ]
          enrichWithResourceAttributes: [
            '*'
          ]
          enrichWithReference: 'applicationInsightsResource'
          name: 'otelMetricsDataSource'
        }
      ]
    }
    directDataSources: {
      otelMetrics: [
        {
          streams: [
            metricsStream
          ]
          enrichWithResourceAttributes: [
            '*'
          ]
          enrichWithReference: 'applicationInsightsResource'
          name: 'otelMetricsDataSourceDirect'
        }
      ]
    }
    destinations: {
      monitoringAccounts: [
        {
          accountResourceId: monitorWorkspaceId
          name: 'monitorWorkspace'
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          metricsStream
        ]
        destinations: [
          'monitorWorkspace'
        ]
      }
    ]
  })
}

resource publisher 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: rule
  name: guid(rule.id, publisherPrincipalId, monitoringMetricsPublisherRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringMetricsPublisherRoleId)
    principalId: publisherPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output ruleId string = rule.id
output metricsEndpoint string = '${endpoint.properties.metricsIngestion.endpoint}/datacollectionRules/${rule.properties.immutableId}/streams/${metricsStream}/otlp/v1/metrics'
