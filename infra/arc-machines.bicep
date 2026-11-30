// Per-server configuration of the Azure Arc-enabled servers: Azure Monitor Agent and the
// association with the data collection rule of the demo.
//
// It is not part of main.bicep because the servers only exist after they connect to
// Azure Arc. scripts/arc-onboard.sh deploys it to the main resource group:
//   az deployment group create -g <rg> -f infra/arc-machines.bicep -p ...
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param tags object = {}

@description('Names of the connected Linux servers.')
param linuxMachineNames array = []

@description('Names of the connected Windows servers.')
param windowsMachineNames array = []

@description('Resource ID of the data collection rule created by main.bicep.')
param dataCollectionRuleId string

resource linuxMachines 'Microsoft.HybridCompute/machines@2024-07-10' existing = [
  for name in linuxMachineNames: {
    name: name
  }
]

resource windowsMachines 'Microsoft.HybridCompute/machines@2024-07-10' existing = [
  for name in windowsMachineNames: {
    name: name
  }
]

resource linuxAgents 'Microsoft.HybridCompute/machines/extensions@2024-07-10' = [
  for (name, i) in linuxMachineNames: {
    parent: linuxMachines[i]
    name: 'AzureMonitorLinuxAgent'
    location: location
    tags: tags
    properties: {
      publisher: 'Microsoft.Azure.Monitor'
      type: 'AzureMonitorLinuxAgent'
      autoUpgradeMinorVersion: true
      enableAutomaticUpgrade: true
    }
  }
]

resource windowsAgents 'Microsoft.HybridCompute/machines/extensions@2024-07-10' = [
  for (name, i) in windowsMachineNames: {
    parent: windowsMachines[i]
    name: 'AzureMonitorWindowsAgent'
    location: location
    tags: tags
    properties: {
      publisher: 'Microsoft.Azure.Monitor'
      type: 'AzureMonitorWindowsAgent'
      autoUpgradeMinorVersion: true
      enableAutomaticUpgrade: true
    }
  }
]

resource linuxAssociations 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = [
  for (name, i) in linuxMachineNames: {
    scope: linuxMachines[i]
    name: 'onprem-monitoring'
    properties: {
      description: 'Guest metrics and logs of the on-premises servers of the demo.'
      dataCollectionRuleId: dataCollectionRuleId
    }
    dependsOn: [
      linuxAgents[i]
    ]
  }
]

resource windowsAssociations 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = [
  for (name, i) in windowsMachineNames: {
    scope: windowsMachines[i]
    name: 'onprem-monitoring'
    properties: {
      description: 'Guest metrics and logs of the on-premises servers of the demo.'
      dataCollectionRuleId: dataCollectionRuleId
    }
    dependsOn: [
      windowsAgents[i]
    ]
  }
]
