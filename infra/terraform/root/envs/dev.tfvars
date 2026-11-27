# dev — docs/02 §2/§9 address plan
environment = "dev"
location    = "southeastasia"
dr_location = "eastasia"
org         = "nw"

hub_cidr          = "172.16.0.0/16"
spoke_cidr        = "172.19.0.0/16"
pod_overlay_cidr  = "172.29.0.0/16"
onprem_cidrs      = ["10.0.0.0/8", "192.168.0.0/16"]

subnets = {
  hub_firewall    = "172.16.0.0/26"   # AzureFirewallSubnet
  hub_gateway     = "172.16.1.0/27"   # GatewaySubnet
  hub_bastion     = "172.16.2.0/26"   # AzureBastionSubnet
  hub_shared      = "172.16.3.0/24"
  spoke_appgw     = "172.19.0.0/24"
  spoke_aks_nodes = "172.19.1.0/22"
  spoke_cae       = "172.19.5.0/23"
  spoke_appsvc    = "172.19.7.0/24"
  spoke_data      = "172.19.8.0/24"
  spoke_mgmt      = "172.19.9.0/24"
  spoke_workloads = "172.19.10.0/24"
}

# Decision deferred — all four built (docs/03). Disable to trim dev cost.
compute_options = {
  aks            = true
  containerapps = true
  appservice    = true
  vmss          = true
}

firewall_sku   = "Standard"
vpn_gw_sku     = "VpnGw1"
connectivity_mode = "vpn"
onprem_asn     = 65001

vm_sku           = "Standard_D2s_v5" # smaller in dev
aks_node_count   = 2
aks_vm_size      = "Standard_D2s_v5"
appsvc_plan_sku  = "B1v3"

tags = {
  workload           = "landing-zone"
  costcenter         = "platform-dev"
  owner              = "platform-team"
  dataclassification = "internal"
  managedby          = "terraform"
}
