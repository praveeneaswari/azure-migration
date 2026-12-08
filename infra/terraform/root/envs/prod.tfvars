# prod — docs/02 §2/§9 address plan
environment = "prod"
location    = "southeastasia"
dr_location = "eastasia"
org         = "nw"

hub_cidr         = "172.18.0.0/16"
spoke_cidr       = "172.21.0.0/16"
pod_overlay_cidr = "172.31.0.0/16"
onprem_cidrs     = ["10.0.0.0/8", "192.168.0.0/16"]

subnets = {
  hub_firewall    = "172.18.0.0/26" # AzureFirewallSubnet
  hub_gateway     = "172.18.1.0/27" # GatewaySubnet
  hub_bastion     = "172.18.2.0/26" # AzureBastionSubnet
  hub_shared      = "172.18.3.0/24"
  spoke_appgw     = "172.21.0.0/24"
  spoke_aks_nodes = "172.21.1.0/22"
  spoke_cae       = "172.21.5.0/23"
  spoke_appsvc    = "172.21.7.0/24"
  spoke_data      = "172.21.8.0/24"
  spoke_mgmt      = "172.21.9.0/24"
  spoke_workloads = "172.21.10.0/24"
}

compute_options = {
  aks           = true
  containerapps = true
  appservice    = true
  vmss          = true
}

# Premium: IDPS + TLS inspection capability (docs/02 §4)
firewall_sku      = "Premium"
vpn_gw_sku        = "VpnGw2" # active-active in prod
connectivity_mode = "vpn"    # flips to "expressroute" when circuit lands
onprem_asn        = 65001

# API Management (docs/10): Standard tier — 99.9% SLA, exclusive static
# egress IPs (auto-wired into the App Service allow list)
apim_sku = "Standard"

# Public frontend ON (docs/02 §7): WAF_v2 App Gateway + public DNS zone are
# the customer-facing edge — the only things a resolver points at. Backend is
# the VMSS internal LB (rehost path); ~$150-200/mo, budgeted in docs/08 §2.
deploy_appgw = true
deploy_dns   = true

# Routing owner: platform rules (80->443, KV cert, VMSS backend) — works
# out of the box. Flip to true to hand the gateway to AGIC when the AKS app
# ships its Ingress + TLS secret; AGIC then drops these platform rules
# (one owner per gateway — docs/03 §2).
deploy_agic = false

vm_sku          = "Standard_D8s_v5"
aks_node_count  = 3
aks_vm_size     = "Standard_D4s_v5"
appsvc_plan_sku = "P1v3"

tags = {
  workload           = "landing-zone"
  costcenter         = "platform-prod"
  owner              = "platform-team"
  dataclassification = "confidential"
  managedby          = "terraform"
}
