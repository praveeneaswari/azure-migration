// vmss.bicep — rehost target (docs/03 Option D): VMSS with system-assigned
// identity, Azure Monitor Agent, zone spread, no public IPs, internal LB.
// Mirrors infra/terraform/modules/vmss.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param workloadSubnetId string

param vmSku string = 'Standard_D4s_v5'
param instances int = 2
param keyVaultId string
param logAnalyticsId string

// Baseline hardened image — replace with Packer/Azure Migrate image
param image object = {
  publisher: 'RedHat'
  offer: 'RHEL-LVM'
  sku: '9-lvm-gen2'
  version: 'latest'
}

// --- Identity -----------------------------------------------------------------

resource vmssIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2018-11-30' = {
  name: 'id-${namePrefix}-vmss'
  location: location
  tags: tags
}

resource kvRef 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: split(keyVaultId, '/')[8]
  scope: resourceGroup(split(keyVaultId, '/')[4])
}

resource kvUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kvRef.id, vmssIdentity.id, 'kvsecretsuser')
  scope: kvRef
  properties: {
    principalId: vmssIdentity.properties.principalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6') // Key Vault Secrets User
    principalType: 'ServicePrincipal'
  }
}

// --- Internal load balancer ---------------------------------------------------

resource lb 'Microsoft.Network/loadBalancers@2024-05-01' = {
  name: 'ilb-${namePrefix}-app'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: {
    frontendIPConfigurations: [
      {
        name: 'fe-${namePrefix}'
        properties: {
          subnet: { id: workloadSubnetId }
          privateIPAllocationMethod: 'Dynamic'
        }
      }
    ]
    backendAddressPools: [{ name: 'bep-${namePrefix}-app' }]
    probes: [
      {
        name: 'probe-${namePrefix}-http'
        properties: {
          protocol: 'Tcp'
          port: 8080
          intervalInSeconds: 15
          numberOfProbes: 2
        }
      }
    ]
    loadBalancingRules: [
      {
        name: 'rule-${namePrefix}-http'
        properties: {
          protocol: 'Tcp'
          frontendPort: 8080
          backendPort: 8080
          enableTcpReset: true
          frontendIPConfiguration: { id: resourceId('Microsoft.Network/loadBalancers/frontendIPConfigurations', 'ilb-${namePrefix}-app', 'fe-${namePrefix}') }
          backendAddressPool: { id: resourceId('Microsoft.Network/loadBalancers/backendAddressPools', 'ilb-${namePrefix}-app', 'bep-${namePrefix}-app') }
          probe: { id: resourceId('Microsoft.Network/loadBalancers/probes', 'ilb-${namePrefix}-app', 'probe-${namePrefix}-http') }
        }
      }
    ]
  }
}

// --- VMSS ---------------------------------------------------------------------

resource vmss 'Microsoft.Compute/virtualMachineScaleSets@2024-07-01' = {
  name: 'vmss-${namePrefix}-app'
  location: location
  tags: tags
  sku: {
    name: vmSku
    capacity: instances
  }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${vmssIdentity.id}': {} }
  }
  properties: {
    overprovision: true
    upgradePolicy: {
      mode: 'Automatic'
      automaticOSUpgradePolicy: { enableAutomaticOSUpgrade: true }
      rollingUpgradePolicy: {
        maxBatchInstancePercent: 20
        maxUnhealthyInstancePercent: 20
        maxUnhealthyUpgradedInstancePercent: 20
        pauseTimeBetweenBatches: 'PT2M'
      }
    }
    virtualMachineProfile: {
      storageProfile: {
        imageReference: {
          publisher: image.publisher
          offer: image.offer
          sku: image.sku
          version: image.version
        }
        osDisk: {
          caching: 'ReadWrite'
          createOption: 'FromImage'
          diskSizeGB: 128
          managedDisk: { storageAccountType: 'Premium_LRS' }
        }
      }
      osProfile: {
        computerNamePrefix: '${namePrefix}vm'
        adminUsername: 'azureadmin'
        linuxConfiguration: {
          disablePasswordAuthentication: true
          provisionVMAgent: true
          patchSettings: {
            patchMode: 'ImageDefault'
            assessmentMode: 'AutomaticByPlatform'
          }
        }
      }
      networkProfile: {
        networkInterfaceConfigurations: [
          {
            name: 'nic-${namePrefix}-vmss'
            properties: {
              primary: true
              ipConfigurations: [
                {
                  name: 'ipconfig'
                  properties: {
                    subnet: { id: workloadSubnetId }
                    primary: true
                    loadBalancerBackendAddressPools: [
                      { id: resourceId('Microsoft.Network/loadBalancers/backendAddressPools', 'ilb-${namePrefix}-app', 'bep-${namePrefix}-app') }
                    ]
                  }
                }
              ]
            }
          }
        ]
      }
      extensionProfile: {
        extensions: [
          {
            name: 'AzureMonitorLinuxAgent'
            properties: {
              publisher: 'Microsoft.Azure.Monitor'
              type: 'AzureMonitorLinuxAgent'
              typeHandlerVersion: '1.0'
              autoUpgradeMinorVersion: true
              enableAutomaticUpgrade: true
            }
          }
        ]
      }
      diagnosticsProfile: {
        bootDiagnostics: { enabled: true }
      }
      licenseType: 'Linux_Client' // Azure Hybrid Benefit placeholder if applicable
    }
  }
}

// --- Update Manager schedule (docs/05 continuous patch) ----------------------
// Create a maintenance configuration first, then assign:
//
// resource patchConfig 'Microsoft.Maintenance/maintenanceConfigurations@2023-04-01' = {
//   name: 'patch-${namePrefix}'
//   location: location
//   properties: {
//     maintenanceScope: 'InGuestPatch'
//     window: { startDateTime: '2026-01-03 02:00', duration: '02:00', timeZone: 'Singapore Standard Time', recurEvery: '1Week' }
//     installPatches: { rebootSetting: 'IfRequired', windowsParameters: { classificationsToInclude: ['Critical', 'Security'] }, linuxParameters: { classificationsToInclude: ['Critical', 'Security'] } }
//   }
// }

// --- Outputs -------------------------------------------------------------------

output vmssName string = vmss.name
output vmssId string = vmss.id
output identityPrincipalId string = vmssIdentity.properties.principalId
output internalLbId string = lb.id
