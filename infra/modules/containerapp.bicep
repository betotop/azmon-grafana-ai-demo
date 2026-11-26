// Container Apps environment and the "Contoso Orders" API.
param location string
param tags object
param environmentName string
@maxLength(32)
param appName string
param logAnalyticsId string
param infrastructureSubnetId string
param identityId string
param identityClientId string
param registryLoginServer string
param imageName string
param minReplicas int
param appInsightsConnectionString string
param sqlServerFqdn string
param sqlDatabaseName string
param storageBlobEndpoint string
param receiptsContainer string
param keyVaultUri string
param chaosSecretName string
param otlpMetricsEndpoint string
param openAiEndpoint string
param openAiDeployment string
param baselineTrafficRpm int
param deploymentEnvironment string

// Shown only until the first `azd deploy` replaces it. It listens on 8080, like the API.
var placeholderImage = 'mcr.microsoft.com/dotnet/samples:aspnetapp'

resource environment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: environmentName
  location: location
  tags: tags
  properties: {
    // Logs flow through a diagnostic setting, so no workspace shared key is needed.
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    // Outbound traffic leaves through the virtual network; ingress stays public.
    vnetConfiguration: {
      infrastructureSubnetId: infrastructureSubnetId
      internal: false
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    zoneRedundant: false
  }
}

resource environmentDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: environment
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsId
    logAnalyticsDestinationType: 'Dedicated'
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

resource app 'Microsoft.App/containerApps@2025-01-01' = {
  name: appName
  location: location
  tags: union(tags, {
    'azd-service-name': 'api'
  })
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    managedEnvironmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8080
        transport: 'auto'
        allowInsecure: false
      }
      registries: [
        {
          server: registryLoginServer
          identity: identityId
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'api'
          image: empty(imageName) ? placeholderImage : imageName
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          // No secret here: every value is an endpoint or a name. Access is granted with RBAC.
          env: [
            {
              name: 'AZURE_CLIENT_ID'
              value: identityClientId
            }
            {
              name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
              value: appInsightsConnectionString
            }
            {
              name: 'OTEL_SERVICE_NAME'
              value: 'contoso-orders-api'
            }
            {
              name: 'OTEL_RESOURCE_ATTRIBUTES'
              value: 'service.version=1.0.0,deployment.environment=${deploymentEnvironment}'
            }
            {
              name: 'SQL_SERVER_FQDN'
              value: sqlServerFqdn
            }
            {
              name: 'SQL_DATABASE'
              value: sqlDatabaseName
            }
            {
              name: 'STORAGE_BLOB_ENDPOINT'
              value: storageBlobEndpoint
            }
            {
              name: 'RECEIPTS_CONTAINER'
              value: receiptsContainer
            }
            {
              name: 'KEY_VAULT_URI'
              value: keyVaultUri
            }
            {
              name: 'CHAOS_SECRET_NAME'
              value: chaosSecretName
            }
            {
              name: 'OTLP_METRICS_ENDPOINT'
              value: otlpMetricsEndpoint
            }
            {
              name: 'AZURE_OPENAI_ENDPOINT'
              value: openAiEndpoint
            }
            {
              name: 'AZURE_OPENAI_DEPLOYMENT'
              value: openAiDeployment
            }
            {
              name: 'BASELINE_TRAFFIC_RPM'
              value: string(baselineTrafficRpm)
            }
          ]
        }
      ]
      scale: {
        minReplicas: minReplicas
        // One replica keeps the injected chaos state consistent during the demo.
        maxReplicas: 1
      }
    }
  }
}

output id string = app.id
output name string = app.name
output uri string = 'https://${app.properties.configuration.ingress.fqdn}'
output environmentId string = environment.id
