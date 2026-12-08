# uat — docs/02 §2/§9 address plan
environment = "uat"
location    = "southeastasia"
dr_location = "eastasia"
org         = "nw"

hub_cidr         = "172.17.0.0/16"
spoke_cidr       = "172.20.0.0/16"
pod_overlay_cidr = "172.30.0.0/16"
onprem_cidrs     = ["10.0.0.0/8", "192.168.0.0/16"]

subnets = {
  hub_firewall    = "172.17.0.0/26" # AzureFirewallSubnet
  hub_gateway     = "172.17.1.0/27" # GatewaySubnet
  hub_bastion     = "172.17.2.0/26" # AzureBastionSubnet
  hub_shared      = "172.17.3.0/24"
  spoke_appgw     = "172.20.0.0/24"
  spoke_aks_nodes = "172.20.1.0/22"
  spoke_cae       = "172.20.5.0/23"
  spoke_appsvc    = "172.20.7.0/24"
  spoke_data      = "172.20.8.0/24"
  spoke_mgmt      = "172.20.9.0/24"
  spoke_workloads = "172.20.10.0/24"
}

# Cost audit (docs/08 §2): uat runs no always-on firewall / VPN gateway
# (~$977/mo saved) — enable both only for release-candidate test windows.
deploy_firewall     = false
deploy_connectivity = false

# API Management ON (docs/10): Consumption tier = $0 idle, per-call billing.
deploy_apim = true

# Public frontend OFF (docs/08 §2): WAF_v2 ≈ $150-200/mo standing — flip on
# only for release-candidate test windows (with deploy_dns + the A record).
deploy_appgw = false
deploy_dns   = true
deploy_agic  = false # AGIC hands the gateway to AKS Ingress (docs/03 §2)

compute_options = {
  aks           = true
  containerapps = true
  appservice    = true
  vmss          = true
}

firewall_sku      = "Standard"
vpn_gw_sku        = "VpnGw1"
connectivity_mode = "vpn"
onprem_asn        = 65001

vm_sku          = "Standard_D4s_v5"
aks_node_count  = 3
aks_vm_size     = "Standard_D4s_v5"
appsvc_plan_sku = "P1v3"

tags = {
  workload           = "landing-zone"
  costcenter         = "platform-uat"
  owner              = "platform-team"
  dataclassification = "internal"
  managedby          = "terraform"
}
