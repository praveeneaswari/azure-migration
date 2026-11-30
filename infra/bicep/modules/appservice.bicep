// appservice.bicep — Linux App Service + staging slot, VNet integration,
// ACR pull via managed identity (docs/03 Option C). Mirrors
// infra/terraform/modules/appservice.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param appsvcSubnetId string
param allowedAccessSubnetId string

param planSku string = 'P1v3'
param acrId string
param logAnalyticsId string

@description('APIM egress IPs to allow alongside the App Gateway subnet (docs/10 §4). Empty for Consumption tier (shared egress).')
param apimPublicIps array = []

// Access restrictions: App Gateway subnet first, then one rule per APIM
// egress IP (priorities 110+, docs/10 §4). For-expressions must be declared
// as variables here — they can't appear inline inside concat().
var baseIpRestrictions = [
  {
    name: 'allow-appgw'
    priority: 100
    action: 'Allow'
    tag: 'ServiceTag'
    ipAddress: 'AppService'
    vnetSubnetResourceId: allowedAccessSubnetId
    description: 'Only App Gateway subnet reaches the app directly'
  }
]
var apimIpRestrictions = [
  for (ip, i) in apimPublicIps: {
    name: 'allow-apim-${i}'
    priority: 110 + i
    action: 'Allow'
    tag: 'IpAddress'
    ipAddress: ip
    description: 'API Management egress (docs/10)'
  }
]

var alwaysOn = planSku != 'B1v3'
var zoneBalanced = contains(['P1v3', 'P2v3', 'P3v3', 'P1v2', 'P2v2'], planSku)
var skuTierMap = {
  B1v3: 'Basic'
  P1v3: 'PremiumV3'
  P2v3: 'PremiumV3'
  P3v3: 'PremiumV3'
  P1v2: 'PremiumV2'
  P2v2: 'PremiumV2'
}

// --- Plan --------------------------------------------------------------------

resource plan 'Microsoft.Web/serverFarms@2023-12-01' = {
  name: 'asp-${namePrefix}'
  location: location
  tags: tags
  kind: 'linux'
  sku: {
    name: planSku
    tier: contains(skuTierMap, planSku) ? skuTierMap[planSku] : 'PremiumV3'
  }
  properties: {
    reserved: true // Linux
    zoneRedundant: zoneBalanced
  }
}

// --- Identity ----------------------------------------------------------------

resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2018-11-30' = {
  name: 'id-${namePrefix}-webapp'
  location: location
  tags: tags
}

resource acrRef 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: split(acrId, '/')[8]
  scope: resourceGroup(split(acrId, '/')[4])
}

// AcrPull and Key Vault Secrets User for the identity are granted in
// modules/rbac.bicep — the security RG, since Bicep forbids cross-RG role
// assignment scope here (BCP139).

// --- Web app (production slot) ----------------------------------------------

resource web 'Microsoft.Web/sites@2023-12-01' = {
  name: 'app-${namePrefix}-web'
  location: location
  tags: tags
  kind: 'linux,container,code'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${appIdentity.id}': {} }
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      alwaysOn: alwaysOn
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      http20Enabled: true
      acrUseManagedIdentityCreds: true // pull via AcrPull-granted UAI (no admin creds)
      vnetRouteAllEnabled: true
      linuxFxVersion: 'DOCKER|${acrRef.properties.loginServer}/sample/app:latest'
      ipSecurityRestrictionsDefaultAction: 'Deny'
      ipSecurityRestrictions: concat(baseIpRestrictions, apimIpRestrictions)
      appSettings: [
        { name: 'DOCKER_ENABLE_CI', value: 'true' }
      ]
    }
  }
}

// --- VNet integration --------------------------------------------------------

resource vnetConn 'Microsoft.Web/sites/networkConfig@2023-12-01' = {
  parent: web
  name: 'virtualNetwork'
  properties: {
    subnetResourceId: appsvcSubnetId
    swiftSupported: true
  }
}

// --- Staging slot -------------------------------------------------------------

resource staging 'Microsoft.Web/sites/slots@2023-12-01' = {
  parent: web
  name: 'staging'
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${appIdentity.id}': {} }
  }
  properties: {
    httpsOnly: true
    siteConfig: {
      alwaysOn: alwaysOn
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      http20Enabled: true
      acrUseManagedIdentityCreds: true
      linuxFxVersion: 'DOCKER|${acrRef.properties.loginServer}/sample/app:latest'
      appSettings: [
        { name: 'WEBSITE_SLOT_SWAP_PHASE', value: 'false' }
      ]
    }
  }
}

// --- Diagnostics --------------------------------------------------------------

resource webDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-web'
  scope: web
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      { category: 'AppServiceHTTPLogs', enabled: true }
      { category: 'AppServiceConsoleLogs', enabled: true }
      { category: 'AppServiceAuditLogs', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

// --- Outputs -------------------------------------------------------------------

output appServiceName string = web.name
output defaultHostname string = web.properties.defaultHostName
output stagingSlotName string = staging.name
output principalId string = appIdentity.properties.principalId
