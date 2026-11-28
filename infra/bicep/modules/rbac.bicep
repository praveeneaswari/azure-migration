// rbac.bicep — AcrPull / Key Vault Secrets User grants for the compute
// identities. Mirrors the azurerm_role_assignment blocks in
// infra/terraform/modules/{aks,appservice,containerapps,vmss}.
//
// This module must live in the security RG (where ACR + Key Vault are):
// Bicep forbids declaring a resource's scope outside the file's own scope
// (BCP139), so the compute modules cannot grant roles cross-RG themselves.
// main.bicep feeds principal IDs here one-way (compute -> rbac), which keeps
// the dependency graph acyclic (security -> compute -> rbac).

targetScope = 'resourceGroup'

param acrId string
param keyVaultId string

@description('AKS kubelet identity — pulls images from ACR.')
param aksKubeletPrincipalId string = ''

@description('AKS workload user-assigned identity — reads Key Vault secrets.')
param aksAppIdentityPrincipalId string = ''

@description('App Service user-assigned identity.')
param appServicePrincipalId string = ''

@description('Container Apps user-assigned identity.')
param containerAppsPrincipalId string = ''

@description('VMSS user-assigned identity (Key Vault only — VMSS does not pull from ACR).')
param vmssPrincipalId string = ''

// ACR and Key Vault live in this resource group — existing references with
// no explicit scope default to the module's scope.
resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: split(acrId, '/')[8]
}

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: split(keyVaultId, '/')[8]
}

var acrPullRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d') // AcrPull
var kvSecretsUserRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6') // Key Vault Secrets User

// --- AKS ---------------------------------------------------------------------

resource aksAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (aksKubeletPrincipalId != '') {
  name: guid(acr.id, aksKubeletPrincipalId, 'acrpull')
  scope: acr
  properties: {
    principalId: aksKubeletPrincipalId
    roleDefinitionId: acrPullRoleDef
    principalType: 'ServicePrincipal'
  }
}

resource aksAppKvUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (aksAppIdentityPrincipalId != '') {
  name: guid(kv.id, aksAppIdentityPrincipalId, 'kvsecretsuser')
  scope: kv
  properties: {
    principalId: aksAppIdentityPrincipalId
    roleDefinitionId: kvSecretsUserRoleDef
    principalType: 'ServicePrincipal'
  }
}

// --- App Service --------------------------------------------------------------

resource appServiceAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (appServicePrincipalId != '') {
  name: guid(acr.id, appServicePrincipalId, 'acrpull')
  scope: acr
  properties: {
    principalId: appServicePrincipalId
    roleDefinitionId: acrPullRoleDef
    principalType: 'ServicePrincipal'
  }
}

resource appServiceKvUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (appServicePrincipalId != '') {
  name: guid(kv.id, appServicePrincipalId, 'kvsecretsuser')
  scope: kv
  properties: {
    principalId: appServicePrincipalId
    roleDefinitionId: kvSecretsUserRoleDef
    principalType: 'ServicePrincipal'
  }
}

// --- Container Apps ------------------------------------------------------------

resource containerAppsAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (containerAppsPrincipalId != '') {
  name: guid(acr.id, containerAppsPrincipalId, 'acrpull')
  scope: acr
  properties: {
    principalId: containerAppsPrincipalId
    roleDefinitionId: acrPullRoleDef
    principalType: 'ServicePrincipal'
  }
}

resource containerAppsKvUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (containerAppsPrincipalId != '') {
  name: guid(kv.id, containerAppsPrincipalId, 'kvsecretsuser')
  scope: kv
  properties: {
    principalId: containerAppsPrincipalId
    roleDefinitionId: kvSecretsUserRoleDef
    principalType: 'ServicePrincipal'
  }
}

// --- VMSS ---------------------------------------------------------------------

resource vmssKvUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (vmssPrincipalId != '') {
  name: guid(kv.id, vmssPrincipalId, 'kvsecretsuser')
  scope: kv
  properties: {
    principalId: vmssPrincipalId
    roleDefinitionId: kvSecretsUserRoleDef
    principalType: 'ServicePrincipal'
  }
}
