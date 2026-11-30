// Simulated on-premises datacenter for the Azure Arc part of the demo.
//
// These are plain Azure VMs in their own resource group and virtual network. After they
// boot, scripts/arc-onboard.sh turns each one into a "server outside Azure" (Azure guest
// agent off, instance metadata service blocked) and connects it to Azure Arc, following
// https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine
// The Arc-enabled server resources are created in the main resource group of the demo.
//
// Nothing here is reachable from the internet: no public IP on the servers and no inbound
// rule. Outbound goes through a NAT gateway, the "internet link" of the datacenter, because
// Azure Arc only needs outbound HTTPS.
param location string
param tags object

@description('Suffix shared by the resource names of the demo.')
param base string

@description('Linux servers: [{ name, image: { publisher, offer, sku }, tags }]')
param linuxServers array

@description('Windows servers: [{ name, image: { publisher, offer, sku }, tags }]')
param windowsServers array

param linuxVmSize string
param windowsVmSize string

@description('Servers that are already connected to Azure Arc. Their VMs are left out of the deployment: once the guest agent is off, Azure cannot apply an update to the VM and the operation never finishes.')
param skipServers array = []

param adminUsername string = 'arcadmin'

@secure()
@description('Local administrator password. Generated per deployment and never stored: the servers are managed through Azure Arc.')
param adminPassword string

// Identity used once per server to get an Azure Resource Manager token for `azcmagent connect`.
// It replaces the service principal secret of the usual at-scale onboarding.
resource onboardingIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-arc-onboarding-${base}'
  location: location
  tags: tags
}

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-onprem-${base}'
  location: location
  tags: tags
  properties: {
    // Default rules only: inbound from the internet is denied.
    securityRules: []
  }
}

resource natPublicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-nat-onprem-${base}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource natGateway 'Microsoft.Network/natGateways@2024-05-01' = {
  name: 'nat-onprem-${base}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    idleTimeoutInMinutes: 4
    publicIpAddresses: [
      {
        id: natPublicIp.id
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-onprem-${base}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '192.168.50.0/24'
      ]
    }
    subnets: [
      {
        name: 'snet-servers'
        properties: {
          addressPrefix: '192.168.50.0/26'
          defaultOutboundAccess: false
          natGateway: {
            id: natGateway.id
          }
          networkSecurityGroup: {
            id: nsg.id
          }
        }
      }
    ]
  }
}

var subnetId = vnet.properties.subnets[0].id
var identityBlock = {
  type: 'UserAssigned'
  userAssignedIdentities: {
    '${onboardingIdentity.id}': {}
  }
}
var securityProfile = {
  securityType: 'TrustedLaunch'
  uefiSettings: {
    secureBootEnabled: true
    vTpmEnabled: true
  }
}

// --- Linux ---------------------------------------------------------------------

resource linuxNics 'Microsoft.Network/networkInterfaces@2024-05-01' = [
  for server in linuxServers: {
    name: 'nic-${server.name}'
    location: location
    tags: tags
    properties: {
      ipConfigurations: [
        {
          name: 'ipconfig1'
          properties: {
            privateIPAllocationMethod: 'Dynamic'
            subnet: {
              id: subnetId
            }
          }
        }
      ]
    }
  }
]

resource linuxVms 'Microsoft.Compute/virtualMachines@2024-11-01' = [
  for (server, i) in linuxServers: if (!contains(skipServers, server.name)) {
    name: server.name
    location: location
    // The onboarding script copies these tags to the Arc-enabled server.
    tags: union(tags, server.tags)
    identity: identityBlock
    properties: {
      hardwareProfile: {
        vmSize: linuxVmSize
      }
      storageProfile: {
        imageReference: {
          publisher: server.image.publisher
          offer: server.image.offer
          sku: server.image.sku
          version: 'latest'
        }
        osDisk: {
          name: 'osdisk-${server.name}'
          createOption: 'FromImage'
          deleteOption: 'Delete'
          managedDisk: {
            storageAccountType: 'StandardSSD_LRS'
          }
        }
      }
      osProfile: {
        computerName: server.name
        adminUsername: adminUsername
        adminPassword: adminPassword
        linuxConfiguration: {
          disablePasswordAuthentication: false
          provisionVMAgent: true
        }
      }
      networkProfile: {
        networkInterfaces: [
          {
            id: linuxNics[i].id
            properties: {
              deleteOption: 'Delete'
            }
          }
        ]
      }
      securityProfile: securityProfile
      diagnosticsProfile: {
        bootDiagnostics: {
          enabled: true
        }
      }
    }
  }
]

// --- Windows -------------------------------------------------------------------

resource windowsNics 'Microsoft.Network/networkInterfaces@2024-05-01' = [
  for server in windowsServers: {
    name: 'nic-${server.name}'
    location: location
    tags: tags
    properties: {
      ipConfigurations: [
        {
          name: 'ipconfig1'
          properties: {
            privateIPAllocationMethod: 'Dynamic'
            subnet: {
              id: subnetId
            }
          }
        }
      ]
    }
  }
]

resource windowsVms 'Microsoft.Compute/virtualMachines@2024-11-01' = [
  for (server, i) in windowsServers: if (!contains(skipServers, server.name)) {
    name: server.name
    location: location
    tags: union(tags, server.tags)
    identity: identityBlock
    properties: {
      hardwareProfile: {
        vmSize: windowsVmSize
      }
      storageProfile: {
        imageReference: {
          publisher: server.image.publisher
          offer: server.image.offer
          sku: server.image.sku
          version: 'latest'
        }
        osDisk: {
          name: 'osdisk-${server.name}'
          createOption: 'FromImage'
          deleteOption: 'Delete'
          managedDisk: {
            storageAccountType: 'StandardSSD_LRS'
          }
        }
      }
      osProfile: {
        computerName: server.name
        adminUsername: adminUsername
        adminPassword: adminPassword
        windowsConfiguration: {
          provisionVMAgent: true
          // Azure Update Manager decides when patches are installed, not Windows Update.
          enableAutomaticUpdates: false
          patchSettings: {
            patchMode: 'Manual'
          }
        }
      }
      networkProfile: {
        networkInterfaces: [
          {
            id: windowsNics[i].id
            properties: {
              deleteOption: 'Delete'
            }
          }
        ]
      }
      securityProfile: securityProfile
      diagnosticsProfile: {
        bootDiagnostics: {
          enabled: true
        }
      }
    }
  }
]

output onboardingIdentityPrincipalId string = onboardingIdentity.properties.principalId
output onboardingIdentityClientId string = onboardingIdentity.properties.clientId
output linuxServerNames array = [for server in linuxServers: server.name]
output windowsServerNames array = [for server in windowsServers: server.name]
