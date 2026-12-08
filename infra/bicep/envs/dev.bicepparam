// dev.bicepparam — docs/02 §2/§9 address plan
using '../main.bicep'

param environment = 'dev'
param location = 'southeastasia'
param org = 'nw'

param hubCidr = '172.16.0.0/16'
param spokeCidr = '172.19.0.0/16'
param podOverlayCidr = '172.29.0.0/16'
param onpremCidrs = ['10.0.0.0/8', '192.168.0.0/16']

param subnets = {
  hubFirewall: '172.16.0.0/26'     // AzureFirewallSubnet
  hubGateway: '172.16.1.0/27'      // GatewaySubnet
  hubBastion: '172.16.2.0/26'      // AzureBastionSubnet
  hubShared: '172.16.3.0/24'
  spokeAppgw: '172.19.0.0/24'
  spokeAksNodes: '172.19.1.0/22'
  spokeCae: '172.19.5.0/23'
  spokeAppsvc: '172.19.7.0/24'
  spokeData: '172.19.8.0/24'
  spokeMgmt: '172.19.9.0/24'
  spokeWorkloads: '172.19.10.0/24'
}

// Cost audit (docs/08 §2): no firewall / no VPN gateway in dev (~$977/mo
// saved); VMSS off — enable briefly for demos. Free Cloud Posture only.
param deployFirewall = false
param deployConnectivity = false

// API Management ON (docs/10): Consumption tier = $0 idle (per-call billing)
param deployApim = true

// Public frontend OFF (docs/08 §2): WAF_v2 ≈ $150-200/mo standing. The
// public DNS zone stays ON (~$0.90/mo) so delegation can be tested.
param deployAppgw = false
param deployDns = true
param deployAgic = false // AGIC needs the gateway — and hands it the routing (docs/03 §2)

// Decision deferred — all four built (docs/03)
param deployAks = true
param deployContainerApps = true
param deployAppService = true
param deployVmss = false

param defenderPlans = {
  virtualMachines: false
  containers: false
  appServices: false
  storageAccounts: false
  keyVaults: false
  sqlServers: false
  kubernetesService: false
  containerRegistry: false
  dns: false
  cloudPosture: true
}

param firewallSku = 'Standard'
param vpnGwSku = 'VpnGw1'
param connectivityMode = 'vpn'
param vmSku = 'Standard_D2s_v5'
param aksNodeCount = 2
param aksVmSize = 'Standard_D2s_v5'
param appsvcPlanSku = 'B1v3'

param tags = {
  workload: 'landing-zone'
  costcenter: 'platform-dev'
  owner: 'platform-team'
  dataclassification: 'internal'
  managedby: 'bicep'
}
