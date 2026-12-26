# sandbox — temporary Free Trial environment (see SANDBOX.md)
# The sandbox-cleanup workflow destroys this environment 72 hours after
# deployment (sandbox_expires_at in Terraform state).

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
# AKS only for this sandbox run: one D2s_v5 system node + one D2s_v5 user
# node (aks_node_count=1 each) use the four-vCPU regional quota. Other
# compute platforms are disabled.
compute_options = {
  aks           = true
  containerapps = false
  appservice    = false
  vmss          = false
}

# New deployment ID resets the sandbox expiry window (72 hours).
deployment_id = "aks-sandbox-20261226"
# GitHub Actions service-principal object ID for sandbox image deployment.
# Must match the CURRENT service principal object ID of app registration
# github-azure-migration-sandbox (the SP object changes if the service
# principal is deleted and recreated — check with:
#   az ad sp show --id <client-id> --query id -o tsv).
github_actions_principal_id = "f7a8585e-530d-4734-95dc-3c982ca04ed2"

# NodePorts open to the Internet via NSG rule 105: the sample-app ingress
# LoadBalancer (30080/30443) and the voting-app ingress LoadBalancer
# (30081/30444). AzureLoadBalancer probes to these are covered by rule 116.
aks_public_lb_nodeports = ["30080", "30443", "30081", "30444"]

# --- SSH (root var.ssh → every Linux build: VM, VMSS, AKS nodes) ------------
# Pinned to the operator's key so `ssh-rsa.pem` (the private half) authenticates
# everywhere this stack builds Linux, instead of each platform minting its own
# key and throwing the private half away. The public key is safe to commit; the
# private key stays local and is gitignored.
#
# To let Terraform mint the pair instead, set public_key = null and export it
# immediately after apply:
#   terraform output -raw ssh_private_key > key.pem && chmod 600 key.pem
ssh = {
  admin_username = "azureadmin"
  public_key     = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCtLTNGul4H9bCJHzon+TSTkaWxb8LrirnyPzSHyrf415ZyG+ysnq4UnDnBi86cBFG/5cLLXhDIj9qLF0HIaDilPkMI3qF1GzO6B9d3egMtkTg5tUacmby3c0Hioj0dnWg4CB+QL4ndoCvjxVjiL4JoTNkyCr92JSDPRK683D1m1t1TOJFFWzR5CMdvyhSId3QTJng6fYCgkZM79a7AoHMB3SdewBlTTJpVpXR434n5NupjUGnGUHzmZCBBZ3jikvHnxAgiOS2jJ1qpmQHikTMr416AoFyBBKSjh5PU5f/sLGpchSxA99/ub0M34MQPFM/AeGEDfQSAKirCz9sRd1ryMRh2eGYgyx9jWKogWlibV2v0ijTKlb+EoRHjnGDfHSAfLH35T4xdkUopD1GdY1pOVxD9Ymz9VeMXWUBcULmRs3jkR/g4vA+tl5gni78uWx/r0ae50O0pgVeq8NTNWYtdsHMvI6sCQgYzUFX8OXmwO/DBtL+8ByNDiIEnmk+ZLkk="
}

# --- Expensive platform pieces: OFF unless noted -------------------------
# firewall ≈ $1.15/hr (~$840/mo) — flip true for a 2-4h demo (~$5), then off
# connectivity (VPN gw) ≈ $0.19/hr (~$137/mo) — creation takes 30-45 min
deploy_firewall     = false
deploy_connectivity = false

# No API gateway is needed for the AKS-only sandbox.
deploy_apim = false

# Application Gateway and custom Azure DNS zone remain disabled; AKS uses NGINX Ingress.
deploy_appgw = false
deploy_dns   = false
deploy_agic  = false

# Public AKS staging endpoint via NGINX Ingress + cert-manager (Let's Encrypt).
deploy_aks_app_routing          = false
deploy_aks_private_app_endpoint = false
aks_app_routing_private_ip      = ""
deploy_aks_public_ingress       = true
aks_public_dns_label            = "nw-staging-app"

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

# Smallest sensible sizes — one node per pool keeps2×D2s_v5 = 4 vCPUs,
# exactly the sandbox's regional quota (system pool + user pool).
vm_sku          = "Standard_D2s_v5"
aks_node_count  = 1
aks_vm_size     = "Standard_D2s_v5"
appsvc_plan_sku = "B1"

# Public hostname uses Azure DNS label (<aks_public_dns_label>.malaysiawest.cloudapp.azure.com)
# when deploy_dns = false; set deploy_dns = true + dns_zone_name for a custom domain.
appgw_hostname = ""

tags = {
  workload           = "landing-zone"
  costcenter         = "sandbox-free-tier"
  owner              = "praveen"
  dataclassification = "internal"
  managedby          = "terraform"
}
