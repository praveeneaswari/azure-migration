# dev — docs/02 §2/§9 address plan
environment = "dev"
location    = "southeastasia"
dr_location = "eastasia"
org         = "nw"

hub_cidr         = "172.16.0.0/16"
spoke_cidr       = "172.19.0.0/16"
pod_overlay_cidr = "172.29.0.0/16"
onprem_cidrs     = ["10.0.0.0/8", "192.168.0.0/16"]

subnets = {
  hub_firewall    = "172.16.0.0/26" # AzureFirewallSubnet
  hub_gateway     = "172.16.1.0/27" # GatewaySubnet
  hub_bastion     = "172.16.2.0/26" # AzureBastionSubnet
  hub_shared      = "172.16.3.0/24"
  spoke_appgw     = "172.19.0.0/24"
  spoke_aks_nodes = "172.19.1.0/22"
  spoke_cae       = "172.19.5.0/23"
  spoke_appsvc    = "172.19.7.0/24"
  spoke_data      = "172.19.8.0/24"
  spoke_mgmt      = "172.19.9.0/24"
  spoke_workloads = "172.19.10.0/24"
}

# Cost audit (docs/08 §2): dev runs no firewall / no VPN gateway (~$977/mo
# saved) and VMSS off by default. Flip flags on briefly for demos, then off.
deploy_firewall     = false
deploy_connectivity = false

# API Management ON (docs/10): Consumption tier bills per call only — $0
# idle, so it never trips the cost audit.
deploy_apim = true

# Public frontend OFF (docs/08 §2): WAF_v2 ≈ $150-200/mo standing. The
# public DNS zone stays ON (~$0.90/mo) so delegation can be tested.
deploy_appgw = false
deploy_dns   = true
# AGIC needs the gateway — and hands it the routing (docs/03 §2)
deploy_agic = false

# Decision deferred — all four built (docs/03). VMSS off in dev by default
# (enable to demo the rehost path; docs/08 §2).
compute_options = {
  aks           = true
  containerapps = true
  appservice    = true
  vmss          = false
}

firewall_sku      = "Standard"
vpn_gw_sku        = "VpnGw1"
connectivity_mode = "vpn"
onprem_asn        = 65001

# Cost audit (docs/08 §2): dev pays only for the free Cloud Posture plan —
# Secure Score + policies stay on, per-resource Defender billing does not.
# uat/prod keep every plan (pre-prod security validation, docs/05 §1).
defender_plans = {
  virtual_machines   = false
  containers         = false
  app_services       = false
  storage_accounts   = false
  key_vaults         = false
  sql_servers        = false
  kubernetes_service = false
  container_registry = false
  dns                = false
  cloud_posture      = true
}

vm_sku          = "Standard_D2s_v5" # smaller in dev
aks_node_count  = 2
aks_vm_size     = "Standard_D2s_v5"
appsvc_plan_sku = "B1v3"

tags = {
  workload           = "landing-zone"
  costcenter         = "platform-dev"
  owner              = "platform-team"
  dataclassification = "internal"
  managedby          = "terraform"
}
