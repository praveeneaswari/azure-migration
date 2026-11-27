// aks.bicep — Azure CNI Overlay cluster (docs/03 Option A).
// Mirrors infra/terraform/modules/aks.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param nodeSubnetId string
param podCidr string

@minValue(1)
param nodeCount int = 3
param vmSize string = 'Standard_D4s_v5'
param acrId string
param keyVaultId string
param logAnalyticsId string

@description('Entra ID group IDs allowed cluster-admin (PIM-managed).')
param adminGroupObjectIds array = []

// --- Cluster -----------------------------------------------------------------

resource aks 'Microsoft.ContainerService/managedClusters@2024-05-01' = {
  name: 'aks-${namePrefix}'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    dnsPrefix: namePrefix
    enableRBAC: true
    disableLocalAccounts: true // Entra-only auth
    oidcIssuerProfile: { enabled: true }
    securityProfile: {
      workloadIdentity: { enabled: true }
      imageCleaner: { enabled: true, intervalHours: 168 }
    }
    autoUpgradeProfile: {
      upgradeChannel: 'patch'
      nodeOSUpgradeChannel: 'NodeImage'
    }
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      podCidr: podCidr
      networkPolicy: 'cilium'
      outboundType: 'userDefinedRouting'
      serviceCidr: '10.0.0.0/16'
      dnsServiceIP: '10.0.0.10'
    }
    azureActiveDirectoryRoleBasedAccessControl: length(adminGroupObjectIds) > 0 ? {
      managed: true
      tenantId: subscription().tenantId
      adminGroupObjectIds: adminGroupObjectIds
      azureRBACEnabled: true
    } : null
    addonProfiles: {
      omsagent: {
        enabled: true
        config: { logAnalyticsWorkspaceResourceID: logAnalyticsId }
      }
      azureKeyvaultSecretsProvider: {
        enabled: true
        config: { enableSecretRotation: 'true' }
      }
    }
    monitorMetrics: { annotationsAllowed: true }
  }
}

// --- System node pool --------------------------------------------------------

resource systemPool 'Microsoft.ContainerService/managedClusters/nodePools@2024-05-01' = {
  parent: aks
  name: 'system'
  properties: {
    vmSize: vmSize
    count: nodeCount
    vnetSubnetID: nodeSubnetId
    mode: 'System'
    availabilityZones: ['1', '2', '3']
    enableAutoScaling: true
    minCount: 2
    maxCount: 5
    osDiskSizeGB: 128
    osDiskType: 'Ephemeral'
    priority: 'Regular'
    nodeLabels: { 'node-type': 'system' }
  }
}

// --- User pool (template — clone per workload team) --------------------------

resource userPool 'Microsoft.ContainerService/managedClusters/nodePools@2024-05-01' = {
  parent: aks
  name: 'user01'
  properties: {
    vmSize: vmSize
    count: nodeCount
    vnetSubnetID: nodeSubnetId
    mode: 'User'
    availabilityZones: ['1', '2', '3']
    enableAutoScaling: true
    minCount: 1
    maxCount: 10
    osDiskSizeGB: 128
    osDiskType: 'Ephemeral'
    nodeLabels: { 'node-type': 'user' }
    nodeTaints: ['workload=standard:NoSchedule']
  }
}

// --- Identities: ACR pull + workload identity -------------------------------

// ACR lives in the security RG — reference it cross-resource-group
resource acrRef 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: split(acrId, '/')[8]
  scope: resourceGroup(split(acrId, '/')[4])
}

resource kvRef 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: split(keyVaultId, '/')[8]
  scope: resourceGroup(split(keyVaultId, '/')[4])
}

resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(acrRef.id, aks.id, 'acrpull')
  scope: acrRef
  properties: {
    principalId: aks.properties.identityProfile.kubeletidentity.objectId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d') // AcrPull
    principalType: 'ServicePrincipal'
  }
}

resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2018-11-30' = {
  name: 'id-${namePrefix}-aks-app'
  location: location
  tags: tags
}

resource appFic 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  parent: appIdentity
  name: 'fic-${namePrefix}-app'
  properties: {
    audiences: ['api://AzureADTokenExchange']
    issuer: aks.properties.oidcIssuerProfile.issuerURL
    subject: 'system:serviceaccount:app:app-sa'
  }
}

resource appKvRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(appIdentity.id, kvRef.id, 'kvsecretsuser')
  scope: kvRef
  properties: {
    principalId: appIdentity.properties.principalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6') // Key Vault Secrets User
    principalType: 'ServicePrincipal'
  }
}

// --- Diagnostics --------------------------------------------------------------

resource aksDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-aks'
  scope: aks
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      { category: 'kube-apiserver', enabled: true }
      { category: 'kube-audit', enabled: true }
      { category: 'kube-audit-admin', enabled: true }
      { category: 'kube-controller-manager', enabled: true }
      { category: 'cluster-autoscaler', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

// --- Outputs -------------------------------------------------------------------

output clusterName string = aks.name
output clusterId string = aks.id
output oidcIssuerUrl string = aks.properties.oidcIssuerProfile.issuerURL
output appIdentityId string = appIdentity.id
output appIdentityClientId string = appIdentity.properties.clientId
