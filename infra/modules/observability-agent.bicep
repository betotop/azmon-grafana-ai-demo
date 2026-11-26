// OPTIONAL - PREVIEW. Azure Copilot Observability Agent resource for autonomous operations:
// it correlates the alerts of the monitored Application Insights resource into Azure Monitor
// issues. Chat and manual deep investigations do NOT need this resource.
// Billing: deep investigations consume Azure Agent Credits. With autoInvestigate = false the
// agent only creates issues and you start investigations by hand.
param name string
param location string
param tags object
param monitorWorkspaceName string
param appInsightsId string
param autoInvestigate bool

var issueContributorRoleId = '8d7ecc5c-f27b-43cf-883f-46409d445502'
var monitoringReaderRoleId = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'

resource monitorWorkspace 'Microsoft.Monitor/accounts@2023-04-03' existing = {
  name: monitorWorkspaceName
}

#disable-next-line BCP081
resource agent 'Microsoft.Monitor/observabilityAgents@2026-05-01-preview' = {
  name: name
  // Must be the region of the Azure Monitor workspace.
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    monitoringAccountId: monitorWorkspace.id
    enabled: true
    operations: [
      {
        type: 'IssueCreation'
        mode: 'Auto'
        instructions: 'Group related alerts of the Contoso Orders API into a single issue. Always create an issue when a failed-requests, response-time or exception-rate alert fires.'
      }
      {
        type: 'Investigation'
        mode: autoInvestigate ? 'Auto' : 'Manual'
      }
    ]
  }
}

#disable-next-line BCP081
resource monitoredApp 'Microsoft.Monitor/observabilityAgents/monitoredResources@2026-05-01-preview' = {
  parent: agent
  name: 'contoso-orders'
  properties: {
    resourceId: appInsightsId
    enabled: true
    isAutonomous: true
  }
}

// The agent writes issues to the Azure Monitor workspace...
resource agentIssueContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: monitorWorkspace
  name: guid(monitorWorkspace.id, agent.id, issueContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', issueContributorRoleId)
    principalId: agent.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ...and reads alerts and telemetry of this resource group only.
resource agentMonitoringReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, agent.id, monitoringReaderRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringReaderRoleId)
    principalId: agent.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output id string = agent.id
output name string = agent.name
