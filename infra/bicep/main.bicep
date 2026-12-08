// ---------------------------------------------------------------------------
// main.bicep — Bicep equivalent of infra/terraform/root.
// Same module set, same address plan (docs/02), compute options gated by
// deploy* params (docs/03 §7). Deploy with:
//   az deployment sub create -g rg-<env> -l southeastasia \
//     -f main.bicep -p infra/bicep/envs/<env>.bicepparam
// ---------------------------------------------------------------------------

targetScope = 'subscription'

// --- Parameters (env files supply values) ----------------------------------

@description('dev | uat | prod | sandbox (sandbox = free-tier trial, see SANDBOX.md)')
@allowed(['dev', 'uat', 'prod', 'sandbox'])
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

// Expensive platform pieces — OFF in sandbox (SANDBOX.md) and in dev/uat
// (cost audit, docs/08 §2): firewall ~$840/mo, VPN gateway ~$137/mo.
// Enable briefly for test windows, then off. ON in prod.
param deployFirewall bool = true
param deployConnectivity bool = true

// API Management — the AWS API Gateway equivalent (docs/10).
// ON by default: Consumption bills per call only, idle cost is $0; prod
// overrides apimSku = 'Standard' (SLA + exclusive static egress IPs).
param deployApim bool = true
@allowed(['Consumption', 'Developer', 'Basic', 'Standard', 'Premium'])
param apimSku string = 'Consumption'
param apimCapacity int = 1

// Public frontend (docs/02 §6/§7): WAF_v2 App Gateway + public DNS zone are
// the customer-facing edge — the only things a customer's resolver points at.
// OFF in sandbox/dev/uat (cost audit, docs/08 §2): WAF_v2 ≈ $150-200/mo
// standing, DNS zone ≈ $0.90/mo. ON in prod.
param deployAppgw bool = true
param deployDns bool = true

// Routing owner (docs/03 §2): false = platform rules (80->443, KV cert,
// VMSS backend); true = AGIC owns listeners/rules from AKS Ingress objects.
// Needs deployAppgw + deployAks — one routing owner per gateway.
param deployAgic bool = false

@description('Public hostname served by the gateway. Empty = www.<dnsZoneName>.')
param appgwHostname string = ''

@description('WAF_v2 capacity units (billed per hour — docs/08).')
param appgwCapacity int = 1

@description('Public DNS zone apex (fill in per environment).')
param dnsZoneName string = 'example.com'

// SKUs / sizing
@allowed(['Standard', 'Premium'])
param firewallSku string = 'Standard'
param vpnGwSku string = 'VpnGw1'

// IPsec pre-shared key for the S2S VPN tunnels. @secure() keeps it out of
// deployment history and template outputs — it used to be a literal
// 'replace-via-pipeline-${i}' committed to git, with no pipeline substitution.
// REQUIRED when deployConnectivity = true (prod). Off in dev/uat/sandbox, so
// an empty default keeps those envs deployable — set it in prod.bicepparam
// via loadTextSecret() / a Key Vault reference.
@secure()
@description('IPsec PSK — set per env from Key Vault. Required when deployConnectivity is true.')
param vpnSharedKey string = ''
param vmSku string = 'Standard_D4s_v5'
param aksNodeCount int = 3
param aksVmSize string = 'Standard_D4s_v5'

// Entra ID group granted AKS cluster-admin via AAD profile. Empty by default
// but MUST be set per environment — with enableAzureRBAC=true and an empty
// admin group nobody can administer the cluster (kubectl gets 403).
@description('Entra ID object IDs of groups granted AKS cluster administrator.')
param aksAdminGroupObjectIds array = []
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

// Azure Firewall always occupies the 4th address of its /26; '' when
// deployFirewall=false (sandbox) so the UDR default route is omitted
var firewallPrivateIp = deployFirewall ? cidrHost(subnets.hubFirewall, 4) : ''

// Public frontend: the A record is derived from the zone + hostname so the
// dns module never has to know about the gateway (no dns <-> appgw cycle).
var appgwHostName = appgwHostname != '' ? appgwHostname : 'www.${dnsZoneName}'
// record name relative to the apex ('' = apex record)
var appgwDnsName = appgwHostName == dnsZoneName ? '' : replace(appgwHostName, '.${dnsZoneName}', '')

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

// --- Azure Policy baseline (mirrors infra/terraform/modules/security) -------
// Definitions are subscription-scoped: policyDefinitions cannot be declared
// from an RG-scoped file (BCP135). Assignments target the spoke RG, matching
// the Terraform azurerm_resource_group_policy_assignment wiring.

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

resource denyDisabledDiagnostics 'Microsoft.Authorization/policyDefinitions@2021-06-01' = {
  name: 'deny-disabled-diagnostics'
  properties: {
    policyType: 'Custom'
    mode: 'Indexed'
    displayName: 'Deny disabled diagnostic settings'
    description: 'Key diagnostic-capable resources must ship logs to Log Analytics.'
    policyRule: {
      if: {
        allOf: [
          { field: 'type', equals: 'Microsoft.KeyVault/vaults' }
          { field: 'Microsoft.Insights/diagnosticSettings/logs[*].enabled', equals: 'false' }
        ]
      }
      then: { effect: 'audit' }
    }
  }
}

// Assignments run in an RG-scoped module: Bicep requires a resource's scope
// to match its file's scope (BCP139), so this subscription-scope file cannot
// declare them with scope: spokeRg directly.
module policyBaseline 'modules/policy-baseline.bicep' = {
  name: 'policy-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    denyPublicNicPolicyDefinitionId: denyPublicNic.id
    denyPublicBlobPolicyDefinitionId: denyPublicBlob.id
    requireTagsPolicyDefinitionId: requireTags.id
  }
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
    hubCidr: hubCidr
    spokeCidr: spokeCidr
    subnets: subnets
    firewallPrivateIp: firewallPrivateIp
  }
}

module firewall 'modules/firewall.bicep' = if (deployFirewall) {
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

// connectivityMode == 'vpn' gates the module: it implements the S2S VPN
// gateway today, while the ExpressRoute block is future work
// (connectivity.bicep), so 'expressroute' deploys no gateway until that
// block is filled in.
module connectivity 'modules/connectivity.bicep' = if (deployConnectivity && connectivityMode == 'vpn') {
  name: 'connectivity-${namePrefix}'
  scope: hubRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    gatewaySubnetId: network.outputs.gatewaySubnetId
    vpnGwSku: vpnGwSku
    onpremCidrs: onpremCidrs
    vpnSharedKey: vpnSharedKey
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
    // userDefinedRouting is only valid when a firewall provides the default route
    deployFirewall: deployFirewall
    nodeCount: aksNodeCount
    vmSize: aksVmSize
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    // Previously never passed, so aadProfile.adminGroupObjectIDs was [] while
    // enableAzureRBAC=true — nobody could administer the cluster and
    // kubectl apply in the pipelines got 403.
    adminGroupObjectIds: aksAdminGroupObjectIds
    // AGIC (docs/03 §2): only when the gateway exists AND AGIC is the chosen
    // routing owner — the gateway module drops its platform rules accordingly.
    deployAgic: deployAgic
    appgwId: appGateway.?outputs.id ?? ''
    appgwSubnetId: network.outputs.spokeSubnetIds.appgw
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
    logAnalyticsId: monitoring.outputs.logAnalyticsId
  }
}

// --- API gateway (docs/10) — APIM fronts the sample app ------------------------
// Declared before appService: appService consumes apim's egress IPs for its
// allow rule. The backend URL comes from naming (app-<prefix>-web), so the
// dependency stays one-way.

module apim 'modules/apim.bicep' = if (deployApim) {
  name: 'apim-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    sku: apimSku
    capacity: apimCapacity
    backendUrl: deployAppService ? 'https://app-${namePrefix}-web.azurewebsites.net' : ''
    appInsightsInstrumentationKey: monitoring.outputs.appInsightsInstrumentationKey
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
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    // APIM egress IPs get an explicit allow rule next to the App Gateway
    // subnet rule — the gateway path must not fight the Deny default (docs/10 §4).
    apimPublicIps: apim.?outputs.publicIps ?? []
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
  }
}

// --- Public frontend (docs/02 §6/§7) ----------------------------------------
// The only address a customer's resolver ever learns: DNS A record -> this
// gateway's static IP. Nothing behind it carries a public IP.

module appGateway 'modules/appgateway.bicep' = if (deployAppgw) {
  name: 'appgw-${namePrefix}'
  scope: spokeRg
  params: {
    namePrefix: namePrefix
    location: location
    tags: envTags
    subnetId: network.outputs.spokeSubnetIds.appgw
    hostname: appgwHostName
    capacity: appgwCapacity
    // One routing owner per gateway: AGIC when enabled (it rewrites
    // listeners, rules and certs from Ingress objects), else platform rules.
    manageRouting: !deployAgic
    // Rehost path: the VMSS internal LB is the backend. Empty when the vmss
    // option is off (502 until a backend is wired).
    backendAddresses: deployVmss ? [vmss.?outputs.ilbPrivateIp ?? ''] : []
    backendPort: 8080
  }
}

// hub RG: DNS lives with the other shared name services (docs/02 §6 puts
// the DNS Private Resolver here too)
module dns 'modules/dns.bicep' = if (deployDns) {
  name: 'dns-${namePrefix}'
  scope: hubRg
  params: {
    zoneName: dnsZoneName
    // A record -> gateway IP. No records when the gateway is off, so the
    // zone still deploys and can be delegated independently (docs/02 §6).
    records: deployAppgw ? [
      {
        name: appgwDnsName
        // lower before cutover so a rollback DNS flip is quick (docs/06 §4)
        ttl: 300
        records: [appGateway.?outputs.publicIp ?? '']
      }
    ] : []
  }
}

// --- Compute identity RBAC (security RG: ACR + Key Vault live here) ---------
// Bicep forbids cross-resource-group role assignments (BCP139), so the
// AcrPull / Key Vault Secrets User grants move out of the compute modules
// into this RG-scoped module. Principal IDs flow one way (compute -> rbac),
// which keeps the dependency graph acyclic:
// monitoring -> security -> compute -> rbac.

module rbac 'modules/rbac.bicep' = {
  name: 'rbac-${namePrefix}'
  scope: securityRg
  params: {
    acrId: security.outputs.acrId
    keyVaultId: security.outputs.keyVaultId
    // .? + ?? keep conditional-module access null-safe (no BCP318): a
    // disabled module yields '' and its role assignments are skipped.
    aksKubeletPrincipalId: aks.?outputs.kubeletPrincipalId ?? ''
    aksAppIdentityPrincipalId: aks.?outputs.appIdentityPrincipalId ?? ''
    appServicePrincipalId: appService.?outputs.principalId ?? ''
    containerAppsPrincipalId: containerApps.?outputs.principalId ?? ''
    vmssPrincipalId: vmss.?outputs.identityPrincipalId ?? ''
  }
}

// --- Outputs ----------------------------------------------------------------

output hubVnetId string = network.outputs.hubVnetId
output spokeVnetId string = network.outputs.spokeVnetId
output firewallPrivateIp string = firewall.?outputs.privateIp ?? ''
output keyVaultUri string = security.outputs.keyVaultUri
output acrLoginServer string = security.outputs.acrLoginServer
output logAnalyticsId string = monitoring.outputs.logAnalyticsId
output apimGatewayUrl string = apim.?outputs.gatewayUrl ?? ''
output apimApiUrl string = apim.?outputs.apiUrl ?? ''
output apimPortalUrl string = apim.?outputs.portalUrl ?? ''
output appgwPublicIp string = appGateway.?outputs.publicIp ?? ''
output appgwHostname string = deployAppgw ? appgwHostName : ''
output publicUrl string = deployAppgw ? 'https://${appgwHostName}' : ''
output publicDnsZoneName string = deployDns ? dnsZoneName : ''
output dnsNameServers array = dns.?outputs.nameServers ?? []
