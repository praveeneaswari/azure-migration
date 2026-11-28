// security.bicep — Key Vault (RBAC), ACR (no admin), Defender plans,
// diagnostics. Mirrors infra/terraform/modules/security (docs/05 §1).
// Azure Policy definitions/assignments live in main.bicep (subscription
// scope — BCP135); compute identity grants live in rbac.bicep (BCP139).

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param logAnalyticsId string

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

@description('Object ID of the deploying principal (pipeline identity) — gets Key Vault Secrets Officer.')
param deployerPrincipalId string = ''

var subscriptionId = subscription().subscriptionId

// --- Key Vault ---------------------------------------------------------------

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-${namePrefix}-${substring(subscriptionId, 0, 6)}'
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enablePurgeProtection: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
  }
}

resource kvRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployerPrincipalId != '') {
  name: guid(kv.id, 'secrets-officer')
  scope: kv
  properties: {
    principalId: deployerPrincipalId
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7') // Key Vault Secrets Officer
    principalType: 'ServicePrincipal'
  }
}

// The deploying principal (pipeline OIDC identity) gets secrets officer via
// the role assignment above; compute identities get AcrPull / Secrets User
// via modules/rbac.bicep (this file's scope is the ACR/KV resource group).

// --- Azure Container Registry -------------------------------------------------

resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'acr${namePrefix}-${substring(subscriptionId, 0, 6)}'
  location: location
  tags: tags
  sku: { name: namePrefix == 'nw-prod' ? 'Premium' : 'Standard' }
  properties: {
    adminUserEnabled: false
    publicNetworkAccess: 'Enabled'
    // Quarantine/export/trust/retention are Premium-only in Azure — same
    // gating as infra/terraform/modules/security (enabled for nw-prod).
    policies: namePrefix == 'nw-prod' ? {
      quarantinePolicy: { status: 'enabled' }
      retentionPolicy: { days: 30, status: 'enabled' }
      trustPolicy: { type: 'Notary' }
      exportPolicy: { status: 'enabled' }
    } : null
    zoneRedundancy: namePrefix == 'nw-prod' ? 'Enabled' : 'Disabled'
  }
}

// --- Defender plans (docs/05 §1) ---------------------------------------------
// Microsoft.Security/pricings is valid at RG scope; mapping mirrors
// azurerm_security_center_subscription_pricing resource_type.

var defenderResourceTypes = {
  virtualMachines: 'VirtualMachines'
  containers: 'Containers'
  appServices: 'AppServices'
  storageAccounts: 'StorageAccounts'
  keyVaults: 'KeyVaults'
  sqlServers: 'SqlServer'
  kubernetesService: 'KubernetesService'
  containerRegistry: 'ContainerRegistry'
  dns: 'Dns'
  cloudPosture: 'CloudPosture'
}

resource defenderPricing 'Microsoft.Security/pricings@2024-01-01' = [
  for item in items(defenderResourceTypes): if (defenderPlans[item.key] == true) {
    name: item.value
    properties: { pricingTier: 'Standard' }
  }
]

// --- Diagnostics --------------------------------------------------------------

resource kvDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-kv'
  scope: kv
  properties: {
    workspaceId: logAnalyticsId
    logs: [{ category: 'AuditEvent', enabled: true }]
  }
}

resource acrDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-acr'
  scope: acr
  properties: {
    workspaceId: logAnalyticsId
    logs: [{ category: 'ContainerRegistryInventory', enabled: true }]
  }
}

// --- Outputs -------------------------------------------------------------------

output keyVaultId string = kv.id
output keyVaultUri string = kv.properties.vaultUri
output acrId string = acr.id
output acrLoginServer string = acr.properties.loginServer
