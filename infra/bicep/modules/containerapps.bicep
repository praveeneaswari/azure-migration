// containerapps.bicep — Container Apps environment (VNet-injected) + reference
// app (docs/03 Option B). Mirrors infra/terraform/modules/containerapps.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object

@allowed(['dev', 'uat', 'prod', 'sandbox'])
param environment string = 'dev'

param caeSubnetId string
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
      internal: true
    }
  }
}

// --- Managed identity for the reference app ---------------------------------

resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2018-11-30' = {
  name: 'id-${namePrefix}-aca-app'
  location: location
  tags: tags
}

// AcrPull and Key Vault Secrets User for the identity are granted in
// modules/rbac.bicep — the security RG, since Bicep forbids cross-RG role
// assignment scope here (BCP139).

// --- Reference app (image replaced by pipeline digest) ----------------------

// Scale to zero in dev/sandbox (free tier); one replica minimum elsewhere.
var minReplicas = contains(['dev', 'sandbox'], environment) ? 0 : 1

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
          probes: [
            {
              type: 'Readiness'
              httpGet: { path: '/healthz', port: 8080 }
              initialDelaySeconds: 5
              periodSeconds: 10
            }
            {
              type: 'Liveness'
              httpGet: { path: '/healthz', port: 8080 }
              initialDelaySeconds: 15
              periodSeconds: 30
            }
          ]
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
output principalId string = appIdentity.properties.principalId
