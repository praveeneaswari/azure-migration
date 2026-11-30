// apim.bicep — Azure API Management, the AWS API Gateway equivalent
// (docs/10). Mirrors infra/terraform/modules/apim: gateway + API (sample-app
// operations), usage plan (product/subscription key), throttling policy,
// named-value backend rewrite, developer portal, App Insights diagnostics.
//
// SKU drives cost + backend reachability (docs/10 §4): Consumption (default,
// $0 idle, shared egress) | Developer | Basic | Standard (prod) | Premium.

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object

@allowed(['Consumption', 'Developer', 'Basic', 'Standard', 'Premium'])
param sku string = 'Consumption'

@description('Units (forced to 0 for Consumption).')
param capacity int = 1

@description('Backend base URL (App Service FQDN). Empty = API/policy skipped.')
param backendUrl string = ''

param publisherName string = 'Platform Team'
param publisherEmail string = 'platform@northwind.example'

param appInsightsInstrumentationKey string
param logAnalyticsId string

var units = sku == 'Consumption' ? 0 : capacity
var apiOn = backendUrl != ''
var subSlice = take(subscription().subscriptionId, 6)

// Static policy XML: the backend host travels as the named value
// {{sample-backend}} (the APIM answer to an API Gateway stage variable —
// also keeps this file free of string interpolation).
var policyXml = '''
<policies>
  <inbound>
    <base />
    <!-- AWS usage-plan throttle: 100 calls/min per subscription key -->
    <rate-limit calls="100" renewal-period="60" />
    <cors allow-credentials="false">
      <allowed-origins><origin>*</origin></allowed-origins>
      <allowed-methods><method>GET</method><method>POST</method></allowed-methods>
      <allowed-headers><header>*</header></allowed-headers>
    </cors>
    <set-backend-service base-url="{{sample-backend}}" />
    <!-- JWT auth (Entra ID) — enable when the app registration exists,
         see docs/10 §5:
    <validate-jwt header-name="Authorization" require-scheme="Bearer"
                  require-expiration-time="true" failed-validation-httpcode="401">
      <openid-config url="https://login.microsoftonline.com/common/v2.0/.well-known/openid-configuration" />
    </validate-jwt>
    -->
  </inbound>
  <backend><base /></backend>
  <outbound>
    <base />
    <set-header name="X-Content-Type-Options" exists-action="override">
      <value>nosniff</value>
    </set-header>
  </outbound>
  <on-error><base /></on-error>
</policies>
'''

// --- Gateway (the "api.xxx.execute-api" equivalent) ---------------------------

resource service 'Microsoft.ApiManagement/service@2022-08-01' = {
  // globally unique: name prefix + subscription slice (same trick as ACR)
  name: 'apim-${namePrefix}-${subSlice}'
  location: location
  tags: tags
  sku: {
    name: sku
    capacity: units
  }
  properties: {
    publisherName: publisherName
    publisherEmail: publisherEmail
  }
}

// --- Named value = backend base URL ({{sample-backend}} in policies) --------

resource backendNamedValue 'Microsoft.ApiManagement/service/namedValues@2022-08-01' = if (apiOn) {
  parent: service
  name: 'sample-backend'
  properties: {
    displayName: 'sample-backend'
    value: backendUrl
  }
}

// --- API + operations (sample-app routes) -------------------------------------

resource api 'Microsoft.ApiManagement/service/apis@2022-08-01' = if (apiOn) {
  parent: service
  name: 'sample-api'
  properties: {
    displayName: 'Sample App API'
    path: 'api'
    protocols: ['https']
    subscriptionRequired: true // usage plan: key required (AWS usage-plan parity)
    description: 'sample-app business endpoints fronted by APIM (docs/10)'
  }
}

resource listItems 'Microsoft.ApiManagement/service/apis/operations@2022-08-01' = if (apiOn) {
  parent: api
  name: 'list-items'
  properties: {
    displayName: 'List items'
    method: 'GET'
    urlTemplate: '/v1/items'
    description: 'GET /api/v1/items?limit=10'
  }
}

resource getItem 'Microsoft.ApiManagement/service/apis/operations@2022-08-01' = if (apiOn) {
  parent: api
  name: 'get-item'
  properties: {
    displayName: 'Get item'
    method: 'GET'
    urlTemplate: '/v1/items/{itemId}'
    description: 'GET /api/v1/items/{itemId}'
    templateParameters: [
      {
        name: 'itemId'
        required: true
        type: 'string'
        description: 'Item ID'
      }
    ]
  }
}

// --- Usage plan (product + subscription key) -----------------------------------

resource starterProduct 'Microsoft.ApiManagement/service/products@2022-08-01' = {
  parent: service
  name: 'starter'
  properties: {
    displayName: 'Starter'
    description: '100 calls/min, subscription key required (docs/10)'
    subscriptionRequired: true
    approvalRequired: false
    state: 'published' // ProductState enum (not the older `published` bool)
  }
}

resource starterHasSampleApi 'Microsoft.ApiManagement/service/products/apis@2022-08-01' = if (apiOn) {
  parent: starterProduct
  name: 'sample-api'
}

resource apiPolicy 'Microsoft.ApiManagement/service/apis/policies@2022-08-01' = if (apiOn) {
  parent: api
  name: 'policy'
  properties: {
    format: 'xml'
    value: policyXml
  }
}

// --- Observability (parity with every other module: LA + App Insights) -------

resource appinsightsLogger 'Microsoft.ApiManagement/service/loggers@2022-08-01' = {
  parent: service
  name: 'appinsights'
  properties: {
    loggerType: 'applicationInsights'
    credentials: {
      instrumentationKey: appInsightsInstrumentationKey
    }
  }
}

resource apiDiagnostic 'Microsoft.ApiManagement/service/apis/diagnostics@2022-08-01' = if (apiOn) {
  parent: api
  name: 'applicationinsights'
  properties: {
    loggerId: appinsightsLogger.id
    // 2022-08-01 contract: alwaysLog enum + sampling object (not the legacy
    // alwaysLogErrors / samplingPercentage flat fields)
    alwaysLog: 'allErrors'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    httpCorrelationProtocol: 'W3C'
    logClientIp: true
  }
}

resource gatewayLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-apim'
  scope: service
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      { category: 'GatewayLogs', enabled: true }
    ]
    metrics: []
  }
}

// --- Outputs --------------------------------------------------------------------

output name string = service.name
output gatewayUrl string = service.properties.gatewayUrl
output portalUrl string = service.properties.portalUrl

// Exclusive egress IPs (Developer/Basic/Standard/Premium); may be empty for
// Consumption — the root module forwards them to the appsvc allow list.
output publicIps array = service.properties.publicIPAddresses ?? []

output apiUrl string = apiOn ? '${service.properties.gatewayUrl}/api/v1/items' : ''
