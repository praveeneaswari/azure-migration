// monitoring.bicep — Log Analytics, App Insights, action group, alerts,
// NSG flow logs. Mirrors infra/terraform/modules/monitoring.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object

// --- Workspace + App Insights ----------------------------------------------

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${namePrefix}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 90
  }
}

resource appi 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${namePrefix}'
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: law.id
  }
}

// --- Action group ------------------------------------------------------------

resource ag 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-${namePrefix}-platform'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'plat'
    enabled: true
    emailReceivers: [
      { name: 'platform-oncall', emailAddress: 'platform-oncall@example.com', useCommonAlertSchema: true }
    ]
    smsReceivers: [
      { name: 'platform-oncall-sms', countryCode: '60', phoneNumber: '12345678' }
    ]
  }
}

// --- Metric alerts (scopes injected) ----------------------------------------

param alertScopes array = []

resource firewallHealthAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = if (length(alertScopes) > 0) {
  name: 'alert-${namePrefix}-firewall-health'
  location: 'global'
  tags: tags
  properties: {
    description: 'Azure Firewall health probe failure'
    severity: 1
    enabled: true
    scopes: alertScopes
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'FirewallHealth'
          metricNamespace: 'Microsoft.Network/azureFirewalls'
          metricName: 'FirewallHealth'
          operator: 'LessThan'
          threshold: 1
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [{ actionGroupId: ag.id }]
  }
}

resource vpnTunnelAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = if (length(alertScopes) > 0) {
  name: 'alert-${namePrefix}-vpn-tunnel-down'
  location: 'global'
  tags: tags
  properties: {
    description: 'S2S VPN tunnel down > 5 min'
    severity: 2
    enabled: true
    scopes: alertScopes
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'TunnelEgress'
          metricNamespace: 'Microsoft.Network/virtualNetworkGateways'
          metricName: 'TunnelEgress'
          operator: 'Equals'
          threshold: 0
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [{ actionGroupId: ag.id }]
  }
}

// --- Network watcher + flow logs -------------------------------------------

resource ntw 'Microsoft.Network/networkWatchers@2024-05-01' = {
  name: 'nw-${namePrefix}'
  location: location
  tags: tags
}

param spokeNsgId string = ''
param flowLogStorageId string = ''

resource flowLog 'Microsoft.Network/networkWatchers/flowLogs@2024-05-01' = if (spokeNsgId != '' && flowLogStorageId != '') {
  parent: ntw
  name: 'nsgflow-${namePrefix}-spoke'
  location: location
  tags: tags
  properties: {
    targetResourceId: spokeNsgId
    storageId: flowLogStorageId
    enabled: true
    retentionPolicy: { days: 30 }
    flowAnalyticsConfiguration: {
      networkWatcherFlowAnalyticsConfiguration: {
        enabled: true
        workspaceId: law.properties.customerId
        workspaceRegion: law.location
      }
    }
  }
}

// --- Outputs ----------------------------------------------------------------

output logAnalyticsId string = law.id
output logAnalyticsName string = law.name
output appInsightsId string = appi.id
output appInsightsConnectionString string = appi.properties.ConnectionString
output appInsightsInstrumentationKey string = appi.properties.InstrumentationKey
output actionGroupId string = ag.id
