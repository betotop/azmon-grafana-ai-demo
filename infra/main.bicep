// Azure Monitor + Azure Managed Grafana + AI demo.
// Subscription-scoped entry point used by `azd up`. Creates one resource group and
// everything inside it, so `azd down --purge` removes the whole demo.
targetScope = 'subscription'

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@minLength(1)
@maxLength(40)
@description('azd environment name. Every resource name derives from it.')
param environmentName string

@minLength(1)
@description('Azure region. It must allow Azure SQL for your subscription and be a region of the Azure Copilot Observability Agent (for example centralus, eastus, westeurope).')
param location string

@description('Object ID of the identity running azd. azd fills this in.')
param principalId string = ''

@allowed([
  'User'
  'ServicePrincipal'
])
@description('Type of the identity running azd.')
param principalType string = 'User'

@description('Email that receives alert notifications. Leave empty to skip the email receiver.')
param alertEmail string = ''

@description('Value of the "owner" tag.')
param owner string = ''

@description('Container image of the API. azd sets it after the first deploy; empty means "use the placeholder image".')
param apiImageName string = ''

@minValue(0)
@maxValue(1)
@description('Minimum replicas of the API. 1 avoids cold starts during a demo; 0 lets it scale to zero.')
param apiMinReplicas int = 1

@description('Run low-volume synthetic traffic inside the API so dynamic thresholds and anomaly detection have a baseline. Keeps SQL awake (extra cost).')
param enableBaselineTraffic bool = false

@description('Send OpenTelemetry metrics straight to the Azure Monitor workspace over OTLP so they can be queried with PromQL.')
param enableOtlpMetrics bool = true

@description('OPTIONAL (pay per token): Microsoft Foundry account with a small chat model used by GET /recommend to produce GenAI telemetry.')
param enableOpenAI bool = false

@description('OPTIONAL (extra cost, slow): AKS Automatic cluster with Managed Prometheus and Container insights.')
param enableAks bool = false

@description('OPTIONAL (extra cost): Azure Load Testing resource.')
param enableLoadTesting bool = false

@description('OPTIONAL (PREVIEW): Azure Copilot Observability Agent resource that groups alerts into issues autonomously.')
param enableObservabilityAgent bool = false

@description('Only with enableObservabilityAgent. true makes the agent run billable deep investigations automatically on the issues it creates.')
param observabilityAgentAutoInvestigate bool = false

@description('OPTIONAL (extra cost): simulated on-premises servers connected with Azure Arc, with monitoring, Azure Update Manager and Azure Policy.')
param enableArc bool = false

@minValue(0)
@maxValue(2)
@description('Only with enableArc. Number of Linux servers (Ubuntu 22.04 and 24.04).')
param arcLinuxServerCount int = 2

@minValue(0)
@maxValue(2)
@description('Only with enableArc. Number of Windows servers (Windows Server 2022 and 2025).')
param arcWindowsServerCount int = 2

@description('Only with enableArc. VM size of the Linux servers. scripts/preflight.sh picks one that the subscription allows in the region.')
param arcLinuxVmSize string = 'Standard_B2als_v2'

@description('Only with enableArc. VM size of the Windows servers (8 GB of memory recommended).')
param arcWindowsVmSize string = 'Standard_B2as_v2'

@description('Only with enableArc. Space-separated names of the servers already connected to Azure Arc. scripts/preflight.sh fills it in so their VMs are not deployed again.')
param arcOnboardedServers string = ''

@secure()
@description('Only with enableArc. Local administrator password of the simulated servers. Random per deployment and not stored anywhere: the servers are managed through Azure Arc.')
param arcAdminPassword string = 'Aa1-${newGuid()}'

@description('Grafana major version of the Azure Managed Grafana workspace.')
param grafanaMajorVersion string = '12'

@description('Chat model deployed when enableOpenAI is true.')
param openAiModelName string = 'gpt-5.4-mini'

@description('Version of the chat model.')
param openAiModelVersion string = '2026-03-17'

@description('Region of the Foundry account. Defaults to the main region.')
param openAiLocation string = location

@description('Region of the Azure Load Testing resource. Defaults to the main region.')
param loadTestingLocation string = location

@secure()
@description('Key that protects POST /admin/chaos. scripts/preflight.sh generates it once per azd environment; the API reads it from Key Vault.')
param chaosApiKey string = newGuid()

// ---------------------------------------------------------------------------
// Naming and tags
// ---------------------------------------------------------------------------

var envAlnum = toLower(replace(replace(environmentName, '-', ''), '_', ''))
var short = take(envAlnum, 10)
var token = take(uniqueString(subscription().id, environmentName, location), 6)
var base = '${short}-${token}'

var tags = {
  'azd-env-name': environmentName
  demo: 'azmon-grafana-ai'
  owner: empty(owner) ? 'unassigned' : owner
}

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${environmentName}'
  location: location
  tags: tags
}

// ---------------------------------------------------------------------------
// Core
// ---------------------------------------------------------------------------

module identity 'modules/identity.bicep' = {
  scope: rg
  name: 'identity'
  params: {
    name: 'id-api-${base}'
    location: location
    tags: tags
  }
}

module network 'modules/network.bicep' = {
  scope: rg
  name: 'network'
  params: {
    name: 'vnet-${base}'
    location: location
    tags: tags
  }
}

module monitoring 'modules/monitoring.bicep' = {
  scope: rg
  name: 'monitoring'
  params: {
    location: location
    tags: tags
    logAnalyticsName: 'log-${base}'
    appInsightsName: 'appi-${base}'
    monitorWorkspaceName: 'amw-${base}'
    actionGroupName: 'ag-${base}'
    alertEmail: alertEmail
    apiPrincipalId: identity.outputs.principalId
    deployerPrincipalId: principalId
    deployerPrincipalType: principalType
  }
}

module grafana 'modules/grafana.bicep' = {
  scope: rg
  name: 'grafana'
  params: {
    name: 'amg-${base}'
    location: location
    tags: tags
    grafanaMajorVersion: grafanaMajorVersion
    monitorWorkspaceName: monitoring.outputs.monitorWorkspaceName
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    deployerPrincipalId: principalId
    deployerPrincipalType: principalType
  }
}

module registry 'modules/registry.bicep' = {
  scope: rg
  name: 'registry'
  params: {
    name: 'cr${short}${token}'
    location: location
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    pullPrincipalId: identity.outputs.principalId
  }
}

module sql 'modules/sql.bicep' = {
  scope: rg
  name: 'sql'
  params: {
    serverName: 'sql-${base}'
    databaseName: 'orders'
    location: location
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    adminIdentityName: identity.outputs.name
    adminIdentityClientId: identity.outputs.clientId
  }
}

module storage 'modules/storage.bicep' = {
  scope: rg
  name: 'storage'
  params: {
    name: 'st${short}${token}'
    location: location
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    apiPrincipalId: identity.outputs.principalId
  }
}

module keyVault 'modules/keyvault.bicep' = {
  scope: rg
  name: 'keyvault'
  params: {
    name: 'kv-${base}'
    location: location
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    apiPrincipalId: identity.outputs.principalId
    deployerPrincipalId: principalId
    deployerPrincipalType: principalType
    chaosApiKey: chaosApiKey
  }
}

module sqlPrivateEndpoint 'modules/private-endpoint.bicep' = {
  scope: rg
  name: 'pe-sql'
  params: {
    name: 'pe-sql-${base}'
    location: location
    tags: tags
    subnetId: network.outputs.privateEndpointsSubnetId
    targetResourceId: sql.outputs.serverId
    groupId: 'sqlServer'
    privateDnsZoneId: network.outputs.sqlZoneId
  }
}

module blobPrivateEndpoint 'modules/private-endpoint.bicep' = {
  scope: rg
  name: 'pe-blob'
  params: {
    name: 'pe-blob-${base}'
    location: location
    tags: tags
    subnetId: network.outputs.privateEndpointsSubnetId
    targetResourceId: storage.outputs.id
    groupId: 'blob'
    privateDnsZoneId: network.outputs.blobZoneId
  }
}

module vaultPrivateEndpoint 'modules/private-endpoint.bicep' = {
  scope: rg
  name: 'pe-vault'
  params: {
    name: 'pe-kv-${base}'
    location: location
    tags: tags
    subnetId: network.outputs.privateEndpointsSubnetId
    targetResourceId: keyVault.outputs.id
    groupId: 'vault'
    privateDnsZoneId: network.outputs.vaultZoneId
  }
}

module otlp 'modules/otlp.bicep' = if (enableOtlpMetrics) {
  scope: rg
  name: 'otlp'
  params: {
    location: location
    tags: tags
    endpointName: 'dce-otlp-${base}'
    ruleName: 'dcr-otlp-${base}'
    appInsightsId: monitoring.outputs.appInsightsId
    monitorWorkspaceId: monitoring.outputs.monitorWorkspaceId
    publisherPrincipalId: identity.outputs.principalId
  }
}

module openAi 'modules/openai.bicep' = if (enableOpenAI) {
  scope: rg
  name: 'openai'
  params: {
    name: 'oai-${base}'
    location: openAiLocation
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    apiPrincipalId: identity.outputs.principalId
    modelName: openAiModelName
    modelVersion: openAiModelVersion
  }
}

module api 'modules/containerapp.bicep' = {
  scope: rg
  name: 'api'
  params: {
    location: location
    tags: tags
    environmentName: 'cae-${base}'
    appName: 'ca-api-${base}'
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    infrastructureSubnetId: network.outputs.containerAppsSubnetId
    identityId: identity.outputs.id
    identityClientId: identity.outputs.clientId
    registryLoginServer: registry.outputs.loginServer
    imageName: apiImageName
    minReplicas: enableBaselineTraffic ? 1 : apiMinReplicas
    appInsightsConnectionString: monitoring.outputs.appInsightsConnectionString
    sqlServerFqdn: sql.outputs.serverFqdn
    sqlDatabaseName: sql.outputs.databaseName
    storageBlobEndpoint: storage.outputs.blobEndpoint
    receiptsContainer: storage.outputs.receiptsContainer
    keyVaultUri: keyVault.outputs.vaultUri
    chaosSecretName: keyVault.outputs.chaosSecretName
    otlpMetricsEndpoint: enableOtlpMetrics ? otlp!.outputs.metricsEndpoint : ''
    openAiEndpoint: enableOpenAI ? openAi!.outputs.endpoint : ''
    openAiDeployment: enableOpenAI ? openAi!.outputs.deploymentName : ''
    baselineTrafficRpm: enableBaselineTraffic ? 12 : 0
    deploymentEnvironment: environmentName
  }
}

module alerts 'modules/alerts.bicep' = {
  scope: rg
  name: 'alerts'
  params: {
    location: location
    tags: tags
    namePrefix: 'contoso-orders'
    appInsightsName: monitoring.outputs.appInsightsName
    actionGroupId: monitoring.outputs.actionGroupId
    healthUrl: '${api.outputs.uri}/health'
  }
}

// ---------------------------------------------------------------------------
// Optional
// ---------------------------------------------------------------------------

module aks 'modules/aks.bicep' = if (enableAks) {
  scope: rg
  name: 'aks'
  params: {
    name: 'aks-${base}'
    location: location
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    monitorWorkspaceId: monitoring.outputs.monitorWorkspaceId
    deployerPrincipalId: principalId
    deployerPrincipalType: principalType
  }
}

module loadTesting 'modules/loadtesting.bicep' = if (enableLoadTesting) {
  scope: rg
  name: 'loadtesting'
  params: {
    name: 'lt-${base}'
    location: loadTestingLocation
    tags: tags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

module observabilityAgent 'modules/observability-agent.bicep' = if (enableObservabilityAgent) {
  scope: rg
  name: 'observability-agent'
  params: {
    name: 'oa-${base}'
    location: location
    tags: tags
    monitorWorkspaceName: monitoring.outputs.monitorWorkspaceName
    appInsightsId: monitoring.outputs.appInsightsId
    autoInvestigate: observabilityAgentAutoInvestigate
  }
}

// Simulated on-premises servers connected with Azure Arc. The VMs that play the role of
// the hardware live in their own resource group; the Arc-enabled servers show up in the
// main one, next to the rest of the demo.
var arcLinuxFleet = [
  {
    name: 'dc1-lnx-web01'
    image: {
      publisher: 'Canonical'
      offer: '0001-com-ubuntu-server-jammy'
      sku: '22_04-lts-gen2'
    }
    tags: {
      Datacenter: 'MTY-DC1'
      City: 'Monterrey'
      Workload: 'web'
      Environment: 'Production'
    }
  }
  {
    name: 'dc2-lnx-db01'
    image: {
      publisher: 'Canonical'
      offer: 'ubuntu-24_04-lts'
      sku: 'server'
    }
    tags: {
      Datacenter: 'CDMX-DC2'
      City: 'CDMX'
      Workload: 'database'
      Environment: 'Production'
    }
  }
]
var arcWindowsFleet = [
  {
    name: 'dc1-win-app01'
    image: {
      publisher: 'MicrosoftWindowsServer'
      offer: 'WindowsServer'
      sku: '2022-datacenter-g2'
    }
    tags: {
      Datacenter: 'MTY-DC1'
      City: 'Monterrey'
      Workload: 'application'
      Environment: 'Production'
    }
  }
  {
    name: 'dc2-win-file01'
    image: {
      publisher: 'MicrosoftWindowsServer'
      offer: 'WindowsServer'
      sku: '2025-datacenter-g2'
    }
    tags: {
      Datacenter: 'CDMX-DC2'
      City: 'CDMX'
      Workload: 'file'
      Environment: 'Production'
    }
  }
]
var arcLinuxServers = take(arcLinuxFleet, arcLinuxServerCount)
var arcWindowsServers = take(arcWindowsFleet, arcWindowsServerCount)

resource onpremRg 'Microsoft.Resources/resourceGroups@2024-03-01' = if (enableArc) {
  name: 'rg-${environmentName}-onprem'
  location: location
  tags: tags
}

module arcDatacenter 'modules/arc-datacenter.bicep' = if (enableArc) {
  scope: onpremRg
  name: 'arc-datacenter'
  params: {
    location: location
    tags: tags
    base: base
    linuxServers: arcLinuxServers
    windowsServers: arcWindowsServers
    linuxVmSize: arcLinuxVmSize
    windowsVmSize: arcWindowsVmSize
    skipServers: empty(arcOnboardedServers) ? [] : split(arcOnboardedServers, ' ')
    adminPassword: arcAdminPassword
  }
}

module arc 'modules/arc.bicep' = if (enableArc) {
  scope: rg
  name: 'arc'
  params: {
    location: location
    tags: tags
    base: base
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    monitorWorkspaceId: monitoring.outputs.monitorWorkspaceId
    actionGroupId: monitoring.outputs.actionGroupId
    onboardingPrincipalId: arcDatacenter!.outputs.onboardingIdentityPrincipalId
  }
}

// ---------------------------------------------------------------------------
// Outputs (azd stores them in the environment; none of them is a secret)
// ---------------------------------------------------------------------------

output AZURE_LOCATION string = location
output AZURE_TENANT_ID string = tenant().tenantId
output AZURE_RESOURCE_GROUP string = rg.name
output AZURE_CONTAINER_REGISTRY_ENDPOINT string = registry.outputs.loginServer

output API_URL string = api.outputs.uri
output API_NAME string = api.outputs.name
output API_RESOURCE_ID string = api.outputs.id
output CONTAINER_APPS_ENVIRONMENT_ID string = api.outputs.environmentId

output GRAFANA_NAME string = grafana.outputs.name
output GRAFANA_ENDPOINT string = grafana.outputs.endpoint

output APPINSIGHTS_NAME string = monitoring.outputs.appInsightsName
output APPINSIGHTS_ID string = monitoring.outputs.appInsightsId
output LOG_ANALYTICS_WORKSPACE_NAME string = monitoring.outputs.logAnalyticsName
output LOG_ANALYTICS_WORKSPACE_ID string = monitoring.outputs.logAnalyticsId
output AZURE_MONITOR_WORKSPACE_NAME string = monitoring.outputs.monitorWorkspaceName
output AZURE_MONITOR_WORKSPACE_ID string = monitoring.outputs.monitorWorkspaceId

output KEY_VAULT_NAME string = keyVault.outputs.name
output KEY_VAULT_ID string = keyVault.outputs.id
output CHAOS_SECRET_NAME string = keyVault.outputs.chaosSecretName
output SQL_SERVER_NAME string = sql.outputs.serverName
output SQL_DATABASE_NAME string = sql.outputs.databaseName
output SQL_DATABASE_ID string = sql.outputs.databaseId
output STORAGE_ACCOUNT_NAME string = storage.outputs.name
output STORAGE_ACCOUNT_ID string = storage.outputs.id

output OPENAI_ENABLED bool = enableOpenAI
output OPENAI_ACCOUNT_ID string = enableOpenAI ? openAi!.outputs.id : ''
output AKS_NAME string = enableAks ? aks!.outputs.name : ''
output LOAD_TESTING_NAME string = enableLoadTesting ? loadTesting!.outputs.name : ''
output OBSERVABILITY_AGENT_NAME string = enableObservabilityAgent ? observabilityAgent!.outputs.name : ''

output ARC_ENABLED bool = enableArc
output ARC_ONPREM_RESOURCE_GROUP string = enableArc ? onpremRg!.name : ''
output ARC_LINUX_SERVERS string = enableArc ? join(arcDatacenter!.outputs.linuxServerNames, ' ') : ''
output ARC_WINDOWS_SERVERS string = enableArc ? join(arcDatacenter!.outputs.windowsServerNames, ' ') : ''
output ARC_ONBOARDING_CLIENT_ID string = enableArc ? arcDatacenter!.outputs.onboardingIdentityClientId : ''
output ARC_DATA_COLLECTION_RULE_ID string = enableArc ? arc!.outputs.dataCollectionRuleId : ''
output ARC_MAINTENANCE_CONFIGURATION_NAME string = enableArc ? arc!.outputs.maintenanceConfigurationName : ''
