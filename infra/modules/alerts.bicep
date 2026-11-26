// Alerting and AIOps signals on the Application Insights resource:
//   - Dynamic-threshold metric alerts (machine-learned baseline). They need 3 days and
//     30 samples of history before they can fire, so static companions fire on day one.
//   - A log search alert (KQL) on the exception rate.
//   - Smart detection "Failure Anomalies" wired to the action group.
//   - A standard availability test against /health.
param location string
param tags object
param namePrefix string
param appInsightsName string
param actionGroupId string
param healthUrl string

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

var metricNamespace = 'microsoft.insights/components'
var dynamicCriteria = 'Microsoft.Azure.Monitor.MultipleResourceMultipleMetricCriteria'
var staticCriteria = 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'

// --- Dynamic thresholds ------------------------------------------------------

resource responseTimeDynamic 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${namePrefix}-response-time-dynamic'
  location: 'global'
  tags: tags
  properties: {
    description: 'Server response time deviates from its learned baseline (dynamic threshold).'
    severity: 2
    enabled: true
    scopes: [
      appInsights.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': dynamicCriteria
      allOf: [
        {
          criterionType: 'DynamicThresholdCriterion'
          name: 'response-time'
          metricNamespace: metricNamespace
          metricName: 'requests/duration'
          timeAggregation: 'Average'
          operator: 'GreaterThan'
          alertSensitivity: 'High'
          failingPeriods: {
            numberOfEvaluationPeriods: 2
            minFailingPeriodsToAlert: 2
          }
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroupId
      }
    ]
  }
}

resource failedRequestsDynamic 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${namePrefix}-failed-requests-dynamic'
  location: 'global'
  tags: tags
  properties: {
    description: 'Failed requests deviate from their learned baseline (dynamic threshold).'
    severity: 2
    enabled: true
    scopes: [
      appInsights.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': dynamicCriteria
      allOf: [
        {
          criterionType: 'DynamicThresholdCriterion'
          name: 'failed-requests'
          metricNamespace: metricNamespace
          metricName: 'requests/failed'
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          alertSensitivity: 'High'
          failingPeriods: {
            numberOfEvaluationPeriods: 2
            minFailingPeriodsToAlert: 2
          }
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroupId
      }
    ]
  }
}

// --- Static companions (fire within minutes on a fresh deployment) ------------

resource responseTimeStatic 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${namePrefix}-response-time-static'
  location: 'global'
  tags: tags
  properties: {
    description: 'Average server response time above 1.5 s for 5 minutes.'
    severity: 2
    enabled: true
    scopes: [
      appInsights.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': staticCriteria
      allOf: [
        {
          criterionType: 'StaticThresholdCriterion'
          name: 'response-time'
          metricNamespace: metricNamespace
          metricName: 'requests/duration'
          timeAggregation: 'Average'
          operator: 'GreaterThan'
          threshold: 1500
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroupId
      }
    ]
  }
}

resource failedRequestsStatic 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${namePrefix}-failed-requests-static'
  location: 'global'
  tags: tags
  properties: {
    description: 'More than 10 failed requests in 5 minutes.'
    severity: 1
    enabled: true
    scopes: [
      appInsights.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': staticCriteria
      allOf: [
        {
          criterionType: 'StaticThresholdCriterion'
          name: 'failed-requests'
          metricNamespace: metricNamespace
          metricName: 'requests/failed'
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 10
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroupId
      }
    ]
  }
}

// --- Log search alert (KQL) ---------------------------------------------------

resource exceptionRate 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = {
  name: '${namePrefix}-exception-rate'
  location: location
  tags: tags
  kind: 'LogAlert'
  properties: {
    displayName: '${namePrefix}-exception-rate'
    description: 'Exceptions per 100 requests above 5% in the last 5 minutes (KQL).'
    severity: 2
    enabled: true
    scopes: [
      appInsights.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      allOf: [
        {
          query: '''
let totalRequests = toscalar(requests | summarize sum(itemCount));
exceptions
| summarize exceptionCount = sum(itemCount)
| extend totalRequests = coalesce(totalRequests, 0)
| extend exceptionRatePct = iff(totalRequests == 0, 0.0, round(100.0 * exceptionCount / totalRequests, 2))
| project exceptionRatePct, exceptionCount, totalRequests
'''
          timeAggregation: 'Maximum'
          metricMeasureColumn: 'exceptionRatePct'
          operator: 'GreaterThan'
          threshold: 5
          failingPeriods: {
            numberOfEvaluationPeriods: 1
            minFailingPeriodsToAlert: 1
          }
        }
      ]
    }
    actions: {
      actionGroups: [
        actionGroupId
      ]
    }
  }
}

// --- Smart detection (Failure Anomalies) --------------------------------------
// Application Insights creates this rule automatically with this exact name; declaring
// it here adopts it and attaches the action group. It learns for 24 hours before detecting.

resource failureAnomalies 'Microsoft.AlertsManagement/smartDetectorAlertRules@2021-04-01' = {
  name: 'Failure Anomalies - ${appInsightsName}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Failure Anomalies notifies you of an unusual rise in the rate of failed HTTP requests or dependency calls.'
    state: 'Enabled'
    severity: 'Sev3'
    frequency: 'PT1M'
    detector: {
      id: 'FailureAnomaliesDetector'
    }
    scope: [
      appInsights.id
    ]
    actionGroups: {
      groupIds: [
        actionGroupId
      ]
    }
  }
}

// --- Availability test --------------------------------------------------------

resource availabilityTest 'Microsoft.Insights/webtests@2022-06-15' = {
  name: '${namePrefix}-health'
  location: location
  tags: union(tags, {
    'hidden-link:${appInsights.id}': 'Resource'
  })
  kind: 'standard'
  properties: {
    SyntheticMonitorId: '${namePrefix}-health'
    Name: '${namePrefix}-health'
    Description: 'Calls GET /health every 5 minutes from three regions.'
    Enabled: true
    Frequency: 300
    Timeout: 30
    Kind: 'standard'
    RetryEnabled: true
    Locations: [
      {
        Id: 'us-va-ash-azr'
      }
      {
        Id: 'us-il-ch1-azr'
      }
      {
        Id: 'us-ca-sjc-azr'
      }
    ]
    Request: {
      RequestUrl: healthUrl
      HttpVerb: 'GET'
      ParseDependentRequests: false
    }
    ValidationRules: {
      ExpectedHttpStatusCode: 200
      SSLCheck: true
      SSLCertRemainingLifetimeCheck: 7
    }
  }
}
