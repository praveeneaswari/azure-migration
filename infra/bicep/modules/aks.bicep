// aks.bicep — Azure CNI Overlay cluster (docs/03 Option A).
// Mirrors infra/terraform/modules/aks.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param nodeSubnetId string
param podCidr string

// Drives outboundType: userDefinedRouting is only valid when a firewall
// supplies the subnet's default route.
param deployFirewall bool = false

@minValue(1)
param nodeCount int = 3
param vmSize string = 'Standard_D4s_v5'
param logAnalyticsId string

@description('Entra ID group IDs allowed cluster-admin (PIM-managed).')
param adminGroupObjectIds array = []

// --- AGIC (docs/03 §2) — ingress via the platform App Gateway ---------------
// Off by default: AGIC takes over the gateway's listeners/rules (see
// appgateway.bicep manageRouting), so exactly one routing owner per gateway.

@description('Enable the applicationgw ingress addon bound to an existing gateway.')
param deployAgic bool = false

@description('Existing Application Gateway ID (required when deployAgic=true).')
param appgwId string = ''

@description('App Gateway subnet — AGIC identity needs Network Contributor on it.')
param appgwSubnetId string = ''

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
      // userDefinedRouting requires a default route (firewall) on the subnet's
      // route table. dev/uat/sandbox run deployFirewall=false, so nodes had a
      // UDR with NO default route, no NAT gateway and no public IPs — they
      // could not reach ACR/MCR/the API server. Fall back to loadBalancer
      // unless a firewall is actually deployed.
      outboundType: deployFirewall ? 'userDefinedRouting' : 'loadBalancer'
      // MUST NOT overlap onpremCidrs (['10.0.0.0/8','192.168.0.0/16'] in every
      // env file). The previous 10.0.0.0/16 sat INSIDE the on-prem /8, so
      // cluster Service traffic could route to on-prem hosts.
      // 100.64.0.0/16 = RFC6598 CGNAT range, free of hub/spoke/pod/on-prem.
      serviceCidr: '100.64.0.0/16'
      // MUST be inside serviceCidr — the old 10.0.0.10 is not a member of
      // 100.64.0.0/16 and Azure rejects that combination.
      dnsServiceIP: '100.64.0.10'
    }
    // Entra RBAC for Kubernetes — required because local accounts are
    // disabled; admins are the supplied groups (may be empty when Azure
    // RBAC grants are used instead).
    aadProfile: {
      adminGroupObjectIDs: adminGroupObjectIds
      tenantID: subscription().tenantId
      enableAzureRBAC: true
    }
    addonProfiles: union({
      omsagent: {
        enabled: true
        config: { logAnalyticsWorkspaceResourceID: logAnalyticsId }
      }
      azureKeyvaultSecretsProvider: {
        enabled: true
        config: { enableSecretRotation: 'true' }
      }
    }, (deployAgic && appgwId != '') ? {
      // AGIC bound to the landing zone's App Gateway — its identity is minted
      // with the cluster and granted RBAC below.
      ingressApplicationGateway: {
        enabled: true
        config: { applicationGatewayId: appgwId }
      }
    } : {})
    // Metric collection profile (TF monitor_metrics parity). kube-state-metrics
    // allowlists (metricAnnotationsAllowList / metricLabelsAllowlist — string
    // fields) can be tuned here when specific annotations/labels are needed.
    azureMonitorProfile: {
      metrics: { enabled: true }
    }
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

// --- Workload identity (federation) ------------------------------------------
// AcrPull (kubelet identity) and Key Vault Secrets User (app identity) are
// granted in modules/rbac.bicep — the security RG, since Bicep forbids
// cross-resource-group role assignment scope here (BCP139).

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

// --- AGIC RBAC (docs/03 §2) ---------------------------------------------------
// The addon identity is minted with the cluster and starts reconciling
// immediately; principalType avoids the AAD replication race. AGIC needs
// Contributor on the gateway (to write listeners/rules) and Network
// Contributor on its subnet (backend pools). Both live in this RG, so the
// grants can stay here (BCP139).

resource appgw 'Microsoft.Network/applicationGateways@2024-05-01' existing = if (deployAgic && appgwId != '') {
  name: split(appgwId, '/')[8]
}

// Subnet IDs resolve to vnet/subnet names by position:
// .../resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>
resource spokeVnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = if (deployAgic && appgwSubnetId != '') {
  name: split(appgwSubnetId, '/')[8]
}

resource appgwSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = if (deployAgic && appgwSubnetId != '') {
  parent: spokeVnet
  name: split(appgwSubnetId, '/')[10]
}

var contributorRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b24988ac-6180-42a0-ab88-20f7382dd24c') // Contributor
var networkContributorRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4d97b98b-1d4f-4787-a291-c67834d212e7') // Network Contributor

resource agicAppgwContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployAgic && appgwId != '') {
  name: guid(appgw.id, 'agic-contributor')
  scope: appgw
  properties: {
    principalId: aks.properties.addonProfiles.ingressApplicationGateway.identity.objectId
    roleDefinitionId: contributorRoleDef
    principalType: 'ServicePrincipal'
  }
}

resource agicSubnetNetworkContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployAgic && appgwId != '') {
  name: guid(appgwId, 'agic-network-contributor')
  scope: appgwSubnet
  properties: {
    principalId: aks.properties.addonProfiles.ingressApplicationGateway.identity.objectId
    roleDefinitionId: networkContributorRoleDef
    principalType: 'ServicePrincipal'
  }
}

output clusterName string = aks.name
output clusterId string = aks.id
output oidcIssuerUrl string = aks.properties.oidcIssuerProfile.issuerURL
output appIdentityId string = appIdentity.id
output appIdentityClientId string = appIdentity.properties.clientId
output appIdentityPrincipalId string = appIdentity.properties.principalId
output kubeletPrincipalId string = aks.properties.identityProfile.kubeletidentity.objectId
