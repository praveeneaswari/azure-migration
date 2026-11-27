// ---------------------------------------------------------------------------
// main.bicep — Bicep equivalent of infra/terraform/root.
// Same module set, same address plan (docs/02), compute options gated by
// deploy* params (docs/03 §7). Deploy with:
//   az deployment sub create -g rg-<env> -l southeastasia \
//     -f main.bicep -p infra/bicep/envs/<env>.bicepparam
// ---------------------------------------------------------------------------

targetScope = 'subscription'

// --- Parameters (env files supply values) ----------------------------------

@description('dev | uat | prod')
@allowed(['dev', 'uat', 'prod'])
param environment string

@description('Primary region')
param location string = 'southeastasia'

@description('Organisation prefix (e.g. nw)')
param org string = 'nw'

@description('Base tags applied to every resource')
param tags object = {
  workload: 'landing-zone'
  dataclassification: 'internal'
  managedby: 'bicep'
}

// Address plan (docs/02 §2)
param hubCidr string
param spokeCidr string
param podOverlayCidr string
param onpremCidrs array = ['10.0.0.0/8', '192.168.0.0/16']

// Subnet CIDRs — same keys as Terraform
param subnets object

// Compute options (docs/03) — decision deferred; flags gate deployments
param deployAks bool = true
param deployContainerApps bool = true
param deployAppService bool = true
param deployVmss bool = true

// SKUs / sizing
@allowed(['Standard', 'Premium'])
param firewallSku string = 'Standard'
param vpnGwSku string = 'VpnGw1'
param vmSku string = 'Standard_D4s_v5'
param aksNodeCount int = 3
param aksVmSize string = 'Standard_D4s_v5'
param appsvcPlanSku string = 'P1v3'

@allowed(['vpn', 'expressroute'])
param connectivityMode string = 'vpn'

// Defender plans (docs/05 §1)
param defenderPlans object = {
  virtualMachines: true
  containers: true
  appServices: true
  storageAccounts: true
  keyVaults: true
  sqlServers: true
  kubernetesService: true
  containerRegistry: true
  dns: true
  cloudPosture: true
}

// --- Locals ----------------------------------------------------------------

var namePrefix = '${org}-${environment}'
var envTags = union(tags, { environment: environment, region: location })

// Azure Firewall always occupies the 4th address of its /26
var firewallPrivateIp = cidrhost(subnets.hubFirewall, 4)

// --- Resource groups -------------------------------------------------------

resource hubRg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${namePrefix}-hub'
  location: location
  tags: envTags
}

resource spokeRg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${namePrefix}-spoke'
  location: location
  tags: envTags
}

resource securityRg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${namePrefix}-security'
  location: location
  tags: envTags
}

resource monitoringRg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${namePrefix}-monitoring'
  location: location
  tags: envTags
}

// --- Module wiring ---------------------------------------------------------

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring-${namePrefix}'
  scope: monitoringRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
  }
}

module security 'modules/security.bicep' = {
  name: 'security-${namePrefix}'
  scope: securityRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    spokeRgId: spokeRg.id
    defenderPlans: defenderPlans
  }
}

module network 'modules/network.bicep' = {
  name: 'network-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    hubRgName: hubRg.name
    spokeRgName: spokeRg.name
    hubCidr: hubCidr
    spokeCidr: spokeCidr
    subnets: subnets
    firewallPrivateIp: firewallPrivateIp
  }
}

module firewall 'modules/firewall.bicep' = {
  name: 'firewall-${namePrefix}'
  scope: hubRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    firewallSubnetId: network.outputs.firewallSubnetId
    sku: firewallSku
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    spokeAddressSpaces: [spokeCidr]
    hubAddressSpace: hubCidr
    onpremCidrs: onpremCidrs
  }
}

module connectivity 'modules/connectivity.bicep' = {
  name: 'connectivity-${namePrefix}'
  scope: hubRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    gatewaySubnetId: network.outputs.gatewaySubnetId
    mode: connectivityMode
    vpnGwSku: vpnGwSku
    onpremCidrs: onpremCidrs
  }
}

// --- Compute options (gated) -----------------------------------------------

module aks 'modules/aks.bicep' = if (deployAks) {
  name: 'aks-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    nodeSubnetId: network.outputs.spokeSubnetIds.aksNodes
    podCidr: podOverlayCidr
    nodeCount: aksNodeCount
    vmSize: aksVmSize
    acrId: security.outputs.acrId
    keyVaultId: security.outputs.keyVaultId
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

module containerApps 'modules/containerapps.bicep' = if (deployContainerApps) {
  name: 'cae-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    environment: environment
    caeSubnetId: network.outputs.spokeSubnetIds.cae
    acrId: security.outputs.acrId
    keyVaultId: security.outputs.keyVaultId
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

module appService 'modules/appservice.bicep' = if (deployAppService) {
  name: 'appsvc-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    appsvcSubnetId: network.outputs.spokeSubnetIds.appsvc
    allowedAccessSubnetId: network.outputs.spokeSubnetIds.appgw
    planSku: appsvcPlanSku
    acrId: security.outputs.acrId
    keyVaultId: security.outputs.keyVaultId
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

module vmss 'modules/vmss.bicep' = if (deployVmss) {
  name: 'vmss-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    workloadSubnetId: network.outputs.spokeSubnetIds.workloads
    vmSku: vmSku
    keyVaultId: security.outputs.keyVaultId
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

// --- Outputs ----------------------------------------------------------------

output hubVnetId string = network.outputs.hubVnetId
output spokeVnetId string = network.outputs.spokeVnetId
output firewallPrivateIp string = firewall.outputs.privateIp
output keyVaultUri string = security.outputs.keyVaultUri
output acrLoginServer string = security.outputs.acrLoginServer
output logAnalyticsId string = monitoring.outputs.logAnalyticsId
