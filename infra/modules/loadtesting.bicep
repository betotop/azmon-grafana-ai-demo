// OPTIONAL (extra cost per virtual-user hour). Azure Load Testing resource.
// scripts/loadtest.sh uploads loadtest/locustfile.py and starts a run.
param name string
param location string
param tags object
param logAnalyticsId string

resource loadTest 'Microsoft.LoadTestService/loadTests@2022-12-01' = {
  name: name
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    description: 'Basic load test for the Contoso Orders API'
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: loadTest
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
  }
}

output id string = loadTest.id
output name string = loadTest.name
