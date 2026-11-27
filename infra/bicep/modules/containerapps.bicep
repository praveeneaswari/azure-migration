// containerapps.bicep — Container Apps environment (VNet-injected) + reference
// app (docs/03 Option B). Mirrors infra/terraform/modules/containerapps.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object

@allowed(['dev', 'uat', 'prod'])
param environment string = 'dev'

param caeSubnetId string
param acrId string
param keyVaultId string
param logAnalyticsId string

// --- Dedicated Log Analytics for the environment ----------------------------

resource acaLaw 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-aca-${namePrefix}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

// --- Environment (VNet-injected, internal) ----------------------------------

resource cae 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-${namePrefix}'
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: { customerId: acaLaw.properties.customerId, sharedKey: acaLaw.listKeys().primarySharedKey }
    }
    vnetConfiguration: {
      infrastructureSubnetId: caeSubnetId
      internalLoadBalancerEnabled: true
    }
  }
}

// --- Managed identity for the reference app ---------------------------------

resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2018-11-30' = {
  name: 'id-${namePrefix}-aca-app'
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

// --- Reference app (image replaced by pipeline digest) ----------------------

var minReplicas = environment == 'dev' ? 0 : 1

resource app 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'ca-${namePrefix}-app'
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${appIdentity.id}': {} }
  }
  properties: {
    managedEnvironmentId: cae.id
    configuration: {
      activeRevisionsMode: 'Multi' // blue/green, instant rollback
      ingress: {
        external: false // internal; App Gateway fronts it
        targetPort: 8080
        transport: 'auto'
        traffic: [{ weight: 100, latestRevision: true }]
      }
    }
    template: {
      containers: [
        {
          name: 'app'
          image: 'mcr.microsoft.com/appsvcs/sample/helloworld:latest' // replaced by pipeline digest
          resources: { cpu: json('0.5'), memory: '1Gi' }
          readinessProbe: {
            httpGet: { path: '/healthz', port: 8080 }
            initialDelaySeconds: 5
            periodSeconds: 10
          }
          livenessProbe: {
            httpGet: { path: '/healthz', port: 8080 }
            initialDelaySeconds: 15
            periodSeconds: 30
          }
        }
      ]
      scale: {
        minReplicas: minReplicas
        maxReplicas: 10
        rules: [
          {
            name: 'http'
            http: { metadata: { concurrentRequests: '50' } }
          }
        ]
      }
    }
  }
}

// --- Diagnostics --------------------------------------------------------------

resource caeDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-cae'
  scope: cae
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      { category: 'ContainerAppConsoleLogs', enabled: true }
      { category: 'ContainerAppSystemLogs', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

// --- Outputs -------------------------------------------------------------------

output environmentId string = cae.id
output appFqdn string = app.properties.configuration.ingress.fqdn
output appRevision string = app.properties.latestRevisionName
output appIdentityId string = appIdentity.id
output appIdentityClientId string = appIdentity.properties.clientId
