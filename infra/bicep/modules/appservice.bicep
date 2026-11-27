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
param keyVaultId string
param logAnalyticsId string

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
    zoneBalancing: zoneBalanced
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

resource kvRef 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: split(keyVaultId, '/')[8]
  scope: resourceGroup(split(keyVaultId, '/')[4])
}

resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(acrRef.id, appIdentity.id, 'acrpull')
  scope: acrRef
  properties: {
    principalId: appIdentity.properties.principalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d') // AcrPull
    principalType: 'ServicePrincipal'
  }
}

resource kvUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kvRef.id, appIdentity.id, 'kvsecretsuser')
  scope: kvRef
  properties: {
    principalId: appIdentity.properties.principalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6') // Key Vault Secrets User
    principalType: 'ServicePrincipal'
  }
}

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
      vnetImagePullEnabled: true
      vnetRouteAllEnabled: true
      linuxFxVersion: 'DOCKER|${acrRef.properties.loginServer}/sample/app:latest'
      ipSecurityRestrictionsDefaultAction: 'Deny'
      ipSecurityRestrictions: [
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
      appSettings: [
        { name: 'DOCKER_ENABLE_CI', value: 'true' }
      ]
      appLogsConfiguration: {
        destination: 'file-system'
      }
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
