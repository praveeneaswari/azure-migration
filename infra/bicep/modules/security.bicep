// security.bicep — Key Vault (RBAC), ACR (no admin), Azure Policy baseline,
// Defender plans, diagnostics. Mirrors infra/terraform/modules/security
// (docs/05 §1).

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param logAnalyticsId string
param spokeRgId string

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
// the role assignment above; app identities get Secrets User per module.

// --- Azure Container Registry -------------------------------------------------

resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'acr${namePrefix}-${substring(subscriptionId, 0, 6)}'
  location: location
  tags: tags
  sku: { name: namePrefix == 'nw-prod' ? 'Premium' : 'Standard' }
  properties: {
    adminUserEnabled: false
    publicNetworkAccess: 'Enabled'
    policies: {
      quarantinePolicy: { status: 'enabled' }
      retentionPolicy: { days: 30, status: 'enabled' }
      trustPolicy: { type: 'Notary' }
      exportPolicy: { enabled: true }
    }
    zoneRedundancy: namePrefix == 'nw-prod' ? 'Enabled' : 'Disabled'
  }
}

// --- Azure Policy baseline (deny public NIC IP, deny public blob) -----------

resource denyPublicNic 'Microsoft.Authorization/policyDefinitions@2021-06-01' = {
  name: 'deny-public-nic-ip'
  properties: {
    policyType: 'Custom'
    mode: 'All'
    displayName: 'Deny public IP on NICs'
    description: 'Workload NICs must not carry public IPs (egress via firewall only).'
    policyRule: {
      if: {
        allOf: [
          { field: 'type', equals: 'Microsoft.Network/networkInterfaces' }
          { field: 'Microsoft.Network/networkInterfaces/ipconfigurations[*].publicIpAddress.id', notEquals: '' }
        ]
      }
      then: { effect: 'deny' }
    }
  }
}

resource denyPublicBlob 'Microsoft.Authorization/policyDefinitions@2021-06-01' = {
  name: 'deny-blob-public-access'
  properties: {
    policyType: 'Custom'
    mode: 'Indexed'
    displayName: 'Deny public blob access'
    description: 'Storage accounts must not allow blob public access.'
    policyRule: {
      if: {
        allOf: [
          { field: 'type', equals: 'Microsoft.Storage/storageAccounts' }
          { field: 'Microsoft.Storage/storageAccounts/allowBlobPublicAccess', notEquals: 'false' }
        ]
      }
      then: { effect: 'deny' }
    }
  }
}

resource requireTags 'Microsoft.Authorization/policyDefinitions@2021-06-01' = {
  name: 'require-standard-tags'
  properties: {
    policyType: 'Custom'
    mode: 'Indexed'
    displayName: 'Require environment tag'
    policyRule: {
      if: { field: 'tags[\'environment\']', exists: 'false' }
      then: { effect: 'audit' }
    }
  }
}

// Assign to the spoke RG via extension (spoke RG is in another scope here,
// so we create a deployment at that scope from root instead — see main.bicep
// comment. For simplicity, assignment happens at subscription level below.)

resource subAssignNic 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-nic-${namePrefix}'
  properties: {
    displayName: 'Baseline: deny public NIC IP'
    policyDefinitionId: denyPublicNic.id
  }
}

resource subAssignBlob 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-blob-${namePrefix}'
  properties: {
    displayName: 'Baseline: deny public blob access'
    policyDefinitionId: denyPublicBlob.id
  }
}

resource subAssignTags 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-tags-${namePrefix}'
  properties: {
    displayName: 'Baseline: require environment tag'
    policyDefinitionId: requireTags.id
  }
}

// --- Defender plans (docs/05 §1) ---------------------------------------------
// Pricing resources are subscription-scoped; created via extension from root.
// Mapping mirrors azurerm_security_center_subscription_pricing resource_type.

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
  for (k, v) in defenderResourceTypes: if (defenderPlans[k] == true) {
    name: v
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
