// Management plane for the Azure Arc-enabled servers of the demo. Everything here lives in
// the main resource group and exists before the first server connects:
//   - Monitoring: one data collection rule (guest OS metrics as OpenTelemetry to the Azure
//     Monitor workspace, syslog and Windows events to Log Analytics) and two alerts.
//   - Update management: a weekly Azure Update Manager schedule with a dynamic scope.
//   - Governance: built-in Azure Policy assignments, including machine configuration audits
//     that run inside the servers.
// Per-server resources (agent extension, rule association) are in infra/arc-machines.bicep,
// deployed by scripts/arc-onboard.sh once the servers are connected.
param location string
param tags object

@description('Suffix shared by the resource names of the demo.')
param base string

param logAnalyticsId string
param monitorWorkspaceId string
param actionGroupId string

@description('Principal ID of the managed identity that onboards the servers.')
param onboardingPrincipalId string

@description('Used to place the first maintenance window in the future.')
param deploymentTime string = utcNow()

var arcMachineType = 'Microsoft.HybridCompute/machines'

// --- Onboarding ----------------------------------------------------------------

// Azure Connected Machine Onboarding: can create Arc-enabled server resources, nothing else.
var onboardingRoleId = 'b64e21ea-ac4e-4cdf-9dc9-5b892992bee7'

resource onboardingRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, onboardingPrincipalId, onboardingRoleId)
  properties: {
    principalId: onboardingPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', onboardingRoleId)
  }
}

// --- Monitoring ------------------------------------------------------------------

// One rule for both operating systems: the Azure Monitor Agent applies the data sources
// that match the server. `any()` because performanceCountersOTel is newer than the
// resource type definition bundled with Bicep.
resource dataCollectionRule 'Microsoft.Insights/dataCollectionRules@2024-03-11' = {
  name: 'dcr-onprem-${base}'
  location: location
  tags: tags
  properties: any({
    description: 'On-premises servers (Azure Arc): OpenTelemetry guest metrics, syslog and Windows events.'
    dataSources: {
      performanceCountersOTel: [
        {
          name: 'otel-guest-metrics'
          streams: [
            'Microsoft-OtelPerfMetrics'
          ]
          samplingFrequencyInSeconds: 60
          // The default metric set of OpenTelemetry-based VM insights (no ingestion charge).
          counterSpecifiers: [
            'system.cpu.time'
            'system.memory.usage'
            'system.filesystem.usage'
            'system.disk.io'
            'system.disk.operations'
            'system.disk.operation_time'
            'system.network.io'
            'system.network.dropped'
            'system.network.errors'
            'system.uptime'
          ]
        }
      ]
      syslog: [
        {
          name: 'syslog-activity'
          streams: [
            'Microsoft-Syslog'
          ]
          facilityNames: [
            'auth'
            'authpriv'
            'cron'
            'user'
          ]
          logLevels: [
            'Info'
            'Notice'
            'Warning'
            'Error'
            'Critical'
            'Alert'
            'Emergency'
          ]
        }
        {
          name: 'syslog-problems'
          streams: [
            'Microsoft-Syslog'
          ]
          facilityNames: [
            'daemon'
            'kern'
            'syslog'
          ]
          logLevels: [
            'Warning'
            'Error'
            'Critical'
            'Alert'
            'Emergency'
          ]
        }
      ]
      windowsEventLogs: [
        {
          name: 'windows-events'
          streams: [
            'Microsoft-Event'
          ]
          xPathQueries: [
            'System!*[System[(Level=1 or Level=2 or Level=3)]]'
            'Application!*[System[(Level=1 or Level=2 or Level=3)]]'
            // Service state changes and the events written by the demo scripts.
            'System!*[System[Provider[@Name=\'Service Control Manager\'] and (EventID=7036 or EventID=7040)]]'
            'Application!*[System[Provider[@Name=\'arc-demo\'] and (Level=0 or Level=4)]]'
          ]
        }
      ]
    }
    destinations: {
      logAnalytics: [
        {
          name: 'logs'
          workspaceResourceId: logAnalyticsId
        }
      ]
      monitoringAccounts: [
        {
          name: 'metrics'
          accountResourceId: monitorWorkspaceId
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          'Microsoft-OtelPerfMetrics'
        ]
        destinations: [
          'metrics'
        ]
      }
      {
        streams: [
          'Microsoft-Syslog'
          'Microsoft-Event'
        ]
        destinations: [
          'logs'
        ]
      }
    ]
  })
}

// A server that stops reporting. The alert targets the Arc-enabled server itself
// (resourceIdColumn), so it shows up on the server and the Observability Agent can use it.
resource heartbeatAlert 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = {
  name: 'onprem-server-heartbeat-lost'
  location: location
  tags: tags
  kind: 'LogAlert'
  properties: {
    displayName: 'onprem-server-heartbeat-lost'
    description: 'An on-premises server (Azure Arc) has not sent a heartbeat for more than 5 minutes.'
    severity: 1
    enabled: true
    scopes: [
      logAnalyticsId
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    overrideQueryTimeRange: 'P2D'
    autoMitigate: true
    criteria: {
      allOf: [
        {
          query: '''
Heartbeat
| where ResourceProvider =~ "Microsoft.HybridCompute"
| summarize LastHeartbeat = max(TimeGenerated) by Computer, _ResourceId
| where LastHeartbeat < ago(5m)
| extend MinutesSilent = datetime_diff("minute", now(), LastHeartbeat)
'''
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          resourceIdColumn: '_ResourceId'
          dimensions: [
            {
              name: 'Computer'
              operator: 'Include'
              values: [
                '*'
              ]
            }
          ]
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

// CPU saturation, written in PromQL over the OpenTelemetry guest metrics.
resource cpuRules 'Microsoft.AlertsManagement/prometheusRuleGroups@2023-03-01' = {
  name: 'onprem-servers'
  location: location
  tags: tags
  properties: {
    description: 'Alerts on the on-premises servers connected with Azure Arc.'
    enabled: true
    interval: 'PT1M'
    scopes: [
      monitorWorkspaceId
    ]
    rules: [
      {
        alert: 'onprem-server-cpu-high'
        enabled: true
        // Azure Monitor labels each guest metric with the resource ID of the server.
        expression: '100 * (1 - sum by ("microsoft.resourceid") (rate({"system.cpu.time", state="idle"}[3m])) / sum by ("microsoft.resourceid") (rate({"system.cpu.time"}[3m]))) > 85'
        for: 'PT1M'
        severity: 2
        annotations: {
          summary: 'CPU above 85% on an on-premises server'
          description: 'An on-premises server has used more than 85 percent of its CPU for several minutes. The label microsoft.resourceid identifies it.'
        }
        resolveConfiguration: {
          autoResolved: true
          timeToResolve: 'PT5M'
        }
        actions: [
          {
            actionGroupId: actionGroupId
          }
        ]
      }
    ]
  }
}

// --- Update management -------------------------------------------------------------

var firstWindowDay = dateTimeAdd(deploymentTime, 'P1D', 'yyyy-MM-dd')

resource maintenance 'Microsoft.Maintenance/maintenanceConfigurations@2023-04-01' = {
  name: 'mc-onprem-${base}'
  location: location
  tags: tags
  properties: {
    maintenanceScope: 'InGuestPatch'
    extensionProperties: {
      InGuestPatchMode: 'User'
    }
    maintenanceWindow: {
      startDateTime: '${firstWindowDay} 08:00'
      duration: '03:00'
      timeZone: 'UTC'
      recurEvery: 'Week Sunday'
    }
    installPatches: {
      rebootSetting: 'IfRequired'
      linuxParameters: {
        classificationsToInclude: [
          'Critical'
          'Security'
        ]
      }
      windowsParameters: {
        classificationsToInclude: [
          'Critical'
          'Security'
        ]
      }
    }
  }
}

// Dynamic scope: every Arc-enabled server of this resource group follows the schedule,
// including the ones that connect later.
resource maintenanceScope 'Microsoft.Maintenance/configurationAssignments@2023-04-01' = {
  name: 'onprem-servers'
  location: location
  properties: {
    maintenanceConfigurationId: maintenance.id
    filter: {
      resourceTypes: [
        arcMachineType
      ]
      osTypes: [
        'Linux'
        'Windows'
      ]
      locations: [
        location
      ]
    }
  }
}

// --- Governance ------------------------------------------------------------------------

// Built-in definitions, assigned to this resource group only. The machine configuration
// audits run inside each server through the Arc agent; no extra extension is needed.
var includeArc = {
  IncludeArcMachines: {
    value: 'true'
  }
}
var policies = [
  {
    name: 'onprem-linux-baseline'
    needsIdentity: true
    definitionId: 'fc9b3da7-8347-4380-8e70-0a0361d8dedd'
    displayName: 'On-prem: Linux servers meet the Azure compute security baseline'
    parameters: includeArc
  }
  {
    name: 'onprem-windows-baseline'
    needsIdentity: true
    definitionId: '72650e9f-97bc-4b2a-ab5f-9781a9fcecbc'
    displayName: 'On-prem: Windows servers meet the Azure compute security baseline'
    parameters: includeArc
  }
  {
    name: 'onprem-ssh-posture'
    needsIdentity: false
    definitionId: 'a8f3e6a6-dcd2-434c-b0f7-6f309ce913b4'
    displayName: 'On-prem: Linux servers have a secure SSH configuration'
    parameters: includeArc
  }
  {
    name: 'onprem-update-check'
    needsIdentity: false
    definitionId: 'bd876905-5b84-4f73-ab2d-2e7a7c4568d9'
    displayName: 'On-prem: servers check for missing updates periodically'
    parameters: {}
  }
  {
    name: 'onprem-linux-agent'
    needsIdentity: false
    definitionId: 'f17d891d-ff20-46f2-bad3-9e0a5403a4d3'
    displayName: 'On-prem: Linux servers run the Azure Monitor Agent'
    parameters: {}
  }
  {
    name: 'onprem-windows-agent'
    needsIdentity: false
    definitionId: 'ec621e21-8b48-403d-a549-fc9023d4747f'
    displayName: 'On-prem: Windows servers run the Azure Monitor Agent'
    parameters: {}
  }
]

// The baseline definitions can also remediate (DeployIfNotExists), so Azure Policy requires
// an identity on their assignments. It gets no role here: the demo only audits.
resource policyAssignments 'Microsoft.Authorization/policyAssignments@2024-04-01' = [
  for policy in policies: {
    name: policy.name
    location: location
    identity: {
      type: policy.needsIdentity ? 'SystemAssigned' : 'None'
    }
    properties: {
      displayName: policy.displayName
      description: 'Azure Monitor + Grafana + AI demo: governance of the servers connected with Azure Arc.'
      policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', policy.definitionId)
      parameters: policy.parameters
      enforcementMode: 'Default'
    }
  }
]

output dataCollectionRuleId string = dataCollectionRule.id
output maintenanceConfigurationId string = maintenance.id
output maintenanceConfigurationName string = maintenance.name
