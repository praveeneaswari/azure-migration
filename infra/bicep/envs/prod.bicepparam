// prod.bicepparam — docs/02 §2/§9 address plan
using '../main.bicep'

param environment = 'prod'
param location = 'southeastasia'
param org = 'nw'

param hubCidr = '172.18.0.0/16'
param spokeCidr = '172.21.0.0/16'
param podOverlayCidr = '172.31.0.0/16'
param onpremCidrs = ['10.0.0.0/8', '192.168.0.0/16']

param subnets = {
  hubFirewall: '172.18.0.0/26'
  hubGateway: '172.18.1.0/27'
  hubBastion: '172.18.2.0/26'
  hubShared: '172.18.3.0/24'
  spokeAppgw: '172.21.0.0/24'
  spokeAksNodes: '172.21.1.0/22'
  spokeCae: '172.21.5.0/23'
  spokeAppsvc: '172.21.7.0/24'
  spokeData: '172.21.8.0/24'
  spokeMgmt: '172.21.9.0/24'
  spokeWorkloads: '172.21.10.0/24'
}

param deployAks = true
param deployContainerApps = true
param deployAppService = true
param deployVmss = true

// Premium: IDPS + TLS inspection capability (docs/02 §4)
param firewallSku = 'Premium'
param vpnGwSku = 'VpnGw2' // active-active in prod
param connectivityMode = 'vpn' // flips to 'expressroute' when circuit lands
param vmSku = 'Standard_D8s_v5'
param aksNodeCount = 3
param aksVmSize = 'Standard_D4s_v5'
param appsvcPlanSku = 'P1v3'

// API Management (docs/10): Standard tier — 99.9% SLA, exclusive static
// egress IPs (auto-wired into the App Service allow list)
param apimSku = 'Standard'

// Public frontend ON (docs/02 §7): WAF_v2 App Gateway + public DNS zone are
// the customer-facing edge — the only things a resolver points at. Backend is
// the VMSS internal LB (rehost path); ~$150-200/mo, budgeted in docs/08 §2.
param deployAppgw = true
param deployDns = true

// Routing owner: platform rules (80->443, KV cert, VMSS backend) — works
// out of the box. Flip to true to hand the gateway to AGIC when the AKS app
// ships its Ingress + TLS secret; AGIC then drops these platform rules
// (one owner per gateway — docs/03 §2).
param deployAgic = false

param tags = {
  workload: 'landing-zone'
  costcenter: 'platform-prod'
  owner: 'platform-team'
  dataclassification: 'confidential'
  managedby: 'bicep'
}
