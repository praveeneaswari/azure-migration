# sandbox — temporary Free Trial environment (see SANDBOX.md)
# The sandbox workflow destroys this environment three hours after deployment.

environment = "sandbox"
location    = "malaysiawest"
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
  spoke_aks_nodes = "172.23.12.0/22"
  spoke_cae       = "172.23.4.0/23"
  spoke_appsvc    = "172.23.7.0/24"
  spoke_data      = "172.23.8.0/24"
  spoke_mgmt      = "172.23.9.0/24"
  spoke_workloads = "172.23.10.0/24"
}

# --- Compute options (docs/03) --------------------------------------------
# AKS is enabled for this short sandbox demo using two D2s_v5 nodes. The
# module disables autoscaling and omits the extra user pool to respect the
# subscription's four-vCPU Dsv5 quota. App Service B1 remains disabled due to
# Malaysia West capacity constraints.
compute_options = {
  aks           = true
  containerapps = true
  appservice    = false
  vmss          = false
}

# Reset the three-hour sandbox expiry for this AKS demo.
deployment_id               = "aks-demo-20261210"
github_actions_principal_id = "308c6571-de91-4308-86a5-0488ebc1650a"

container_port       = 80
container_probe_path = "/"

# --- Expensive platform pieces: OFF unless noted -------------------------
# firewall ≈ $1.15/hr (~$840/mo) — flip true for a 2-4h demo (~$5), then off
# connectivity (VPN gw) ≈ $0.19/hr (~$137/mo) — creation takes 30-45 min
deploy_firewall     = false
deploy_connectivity = false

# API Management ON (docs/10): Consumption tier = $0 idle (pay per call) —
# the gateway demo costs nothing while it waits for traffic.
deploy_apim = true

# Use the Container Apps platform hostname and managed TLS; no public DNS zone
# or self-signed Application Gateway listener is needed for the sandbox.
deploy_appgw = false
deploy_dns   = false
deploy_agic  = false

firewall_sku      = "Standard"
vpn_gw_sku        = "VpnGw1"
connectivity_mode = "vpn"
onprem_asn        = 65001

# Keep subscription-level Defender plans disabled in the sandbox. Paid plans
# can exceed the trial budget and are managed outside the GitHub deployment.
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
  cloud_posture      = false
}

# Smallest sensible sizes
vm_sku          = "Standard_D2s_v5"
aks_node_count  = 2
aks_vm_size     = "Standard_D2s_v5"
appsvc_plan_sku = "B1"

# No custom hostname/DNS; the workflow reports the gateway IP endpoint.
appgw_hostname = ""

tags = {
  workload           = "landing-zone"
  costcenter         = "sandbox-free-tier"
  owner              = "praveen"
  dataclassification = "internal"
  managedby          = "terraform"
}
