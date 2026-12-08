# sandbox — FREE-TIER TRIAL environment (see SANDBOX.md)
# Fits inside Azure's $200/30-day free credit with room for short demos.
#
# Always-on cost ≈ $20-25/mo (ACR + App Service B1v3 + ACA at scale-to-zero
# + Log Analytics within free tier; fabric resources free).
# Expensive pieces are OFF by default — see demo toggles below.

environment = "sandbox"
location    = "southeastasia"
dr_location = "eastasia"
org         = "nw"

# Reserved ranges from docs/02 §2 (172.22–172.28 reserved for DR/future)
hub_cidr         = "172.22.0.0/16"
spoke_cidr       = "172.23.0.0/16"
pod_overlay_cidr = "172.24.0.0/16"
onprem_cidrs     = ["10.0.0.0/8", "192.168.0.0/16"]

subnets = {
  hub_firewall    = "172.22.0.0/26" # AzureFirewallSubnet (used only when firewall on)
  hub_gateway     = "172.22.1.0/27" # GatewaySubnet (used only when connectivity on)
  hub_bastion     = "172.22.2.0/26" # AzureBastionSubnet
  hub_shared      = "172.22.3.0/24"
  spoke_appgw     = "172.23.0.0/24"
  spoke_aks_nodes = "172.23.1.0/22"
  spoke_cae       = "172.23.5.0/23"
  spoke_appsvc    = "172.23.7.0/24"
  spoke_data      = "172.23.8.0/24"
  spoke_mgmt      = "172.23.9.0/24"
  spoke_workloads = "172.23.10.0/24"
}

# --- Compute options (docs/03) --------------------------------------------
# Cheap/always-on: containerapps (scale-to-zero) + appservice (B1v3).
# Expensive: aks (~$70/mo for 2×D2s_v5), vmss (~$50/mo) — enable for a
# short demo, then set back to false and apply (SANDBOX.md §5).
compute_options = {
  aks           = false
  containerapps = true
  appservice    = true
  vmss          = false
}

# --- Expensive platform pieces: OFF (SANDBOX.md §5 demo toggles) ----------
# firewall ≈ $1.15/hr (~$840/mo) — flip true for a 2-4h demo (~$5), then off
# connectivity (VPN gw) ≈ $0.19/hr (~$137/mo) — creation takes 30-45 min
deploy_firewall     = false
deploy_connectivity = false

# API Management ON (docs/10): Consumption tier = $0 idle (pay per call) —
# the gateway demo costs nothing while it waits for traffic.
deploy_apim = true

# Public frontend OFF — WAF_v2 ≈ $150-200/mo and a DNS zone ≈ $0.90/mo;
# SANDBOX.md promises $0 standing cost. Flip both on for a short demo.
deploy_appgw = false
deploy_dns   = false
deploy_agic  = false

firewall_sku      = "Standard"
vpn_gw_sku        = "VpnGw1"
connectivity_mode = "vpn"
onprem_asn        = 65001

# SANDBOX.md promises Defender FREE tier. Without this override every paid
# plan defaulted to true (~$30-60/mo standing), breaking the free-tier
# contract. Cloud Posture is the only free plan.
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

# Smallest sensible sizes
vm_sku          = "Standard_D2s_v5"
aks_node_count  = 2
aks_vm_size     = "Standard_D2s_v5"
appsvc_plan_sku = "B1v3"

tags = {
  workload           = "landing-zone"
  costcenter         = "sandbox-free-tier"
  owner              = "praveen"
  dataclassification = "internal"
  managedby          = "terraform"
}
