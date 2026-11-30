// sandbox.bicepparam — FREE-TIER TRIAL environment (see SANDBOX.md)
// Always-on ≈ $20-25/mo; expensive pieces off by default (demo toggles below).
using '../main.bicep'

param environment = 'sandbox'
param location = 'southeastasia'
param org = 'nw'

// Reserved ranges from docs/02 §2 (172.22–172.28 reserved for DR/future)
param hubCidr = '172.22.0.0/16'
param spokeCidr = '172.23.0.0/16'
param podOverlayCidr = '172.24.0.0/16'
param onpremCidrs = ['10.0.0.0/8', '192.168.0.0/16']

param subnets = {
  hubFirewall: '172.22.0.0/26'     // AzureFirewallSubnet (only when firewall on)
  hubGateway: '172.22.1.0/27'      // GatewaySubnet (only when connectivity on)
  hubBastion: '172.22.2.0/26'      // AzureBastionSubnet
  hubShared: '172.22.3.0/24'
  spokeAppgw: '172.23.0.0/24'
  spokeAksNodes: '172.23.1.0/22'
  spokeCae: '172.23.5.0/23'
  spokeAppsvc: '172.23.7.0/24'
  spokeData: '172.23.8.0/24'
  spokeMgmt: '172.23.9.0/24'
  spokeWorkloads: '172.23.10.0/24'
}

// Cheap/always-on: containerapps (scale-to-zero) + appservice (B1v3).
// aks/vmss: enable for a short demo, then false + apply (SANDBOX.md §5).
param deployAks = false
param deployContainerApps = true
param deployAppService = true
param deployVmss = false

// Expensive: firewall ~$1.15/hr, VPN gw ~$0.19/hr — demo toggles (SANDBOX.md §5)
param deployFirewall = false
param deployConnectivity = false

// API Management ON (docs/10): Consumption tier = $0 idle (per-call billing)
param deployApim = true

param firewallSku = 'Standard'
param vpnGwSku = 'VpnGw1'
param connectivityMode = 'vpn'
param vmSku = 'Standard_D2s_v5'
param aksNodeCount = 2
param aksVmSize = 'Standard_D2s_v5'
param appsvcPlanSku = 'B1v3'

param tags = {
  workload: 'landing-zone'
  costcenter: 'sandbox-free-tier'
  owner: 'praveen'
  dataclassification: 'internal'
  managedby: 'bicep'
}
