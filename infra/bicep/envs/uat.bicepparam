// uat.bicepparam — docs/02 §2/§9 address plan
using '../main.bicep'

param environment = 'uat'
param location = 'southeastasia'
param org = 'nw'

param hubCidr = '172.17.0.0/16'
param spokeCidr = '172.20.0.0/16'
param podOverlayCidr = '172.30.0.0/16'
param onpremCidrs = ['10.0.0.0/8', '192.168.0.0/16']

param subnets = {
  hubFirewall: '172.17.0.0/26'
  hubGateway: '172.17.1.0/27'
  hubBastion: '172.17.2.0/26'
  hubShared: '172.17.3.0/24'
  spokeAppgw: '172.20.0.0/24'
  spokeAksNodes: '172.20.1.0/22'
  spokeCae: '172.20.5.0/23'
  spokeAppsvc: '172.20.7.0/24'
  spokeData: '172.20.8.0/24'
  spokeMgmt: '172.20.9.0/24'
  spokeWorkloads: '172.20.10.0/24'
}

// Cost audit (docs/08 §2): no always-on firewall / VPN gateway in uat
// (~$977/mo saved) — enable for release-candidate test windows only.
param deployFirewall = false
param deployConnectivity = false

// API Management ON (docs/10): Consumption tier = $0 idle (per-call billing)
param deployApim = true

param deployAks = true
param deployContainerApps = true
param deployAppService = true
param deployVmss = true

param firewallSku = 'Standard'
param vpnGwSku = 'VpnGw1'
param connectivityMode = 'vpn'
param vmSku = 'Standard_D4s_v5'
param aksNodeCount = 3
param aksVmSize = 'Standard_D4s_v5'
param appsvcPlanSku = 'P1v3'

param tags = {
  workload: 'landing-zone'
  costcenter: 'platform-uat'
  owner: 'platform-team'
  dataclassification: 'internal'
  managedby: 'bicep'
}
