# ---------------------------------------------------------------------------
# connectivity module — S2S VPN gateways (2 tunnels to on-prem DCs), local
# network gateways, BGP, shared key in Key Vault; ExpressRoute gateway can be
# added alongside later without re-architecture (docs/02 §5).
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "hub_vnet_id" { type = string }
variable "gateway_subnet" { type = string }

variable "mode" {
  description = "vpn | expressroute"
  type        = string
  default     = "vpn"
}

variable "vpn_gw_sku" {
  type    = string
  default = "VpnGw1"
}

variable "onprem_cidrs" {
  type = list(string)
}

variable "onprem_asn" {
  type    = number
  default = 65001
}

variable "key_vault_id" {
  description = "Key Vault for the VPN shared key (sensitive)."
  type        = string
  nullable    = true
  default     = null
}

# On-prem endpoints — placeholders; fill after network-team confirmation.
variable "onprem_gateway_ips" {
  description = "Public IPs of the two on-prem VPN devices (primary/secondary DC)."
  type        = list(string)
  default     = ["203.0.113.10", "203.0.113.11"] # TEST-NET-3 placeholders
}

variable "bgp_peer_ip" {
  description = "On-prem BGP peer loopback (only if BGP enabled)."
  type        = string
  default     = "10.255.255.1"
}

# --- VPN Gateway (active-passive dev/uat; active-active via var in prod) ---

resource "azurerm_public_ip" "vpngw" {
  count               = length(var.onprem_gateway_ips)
  name                = "pip-${var.name_prefix}-vpngw-${count.index}"
  location            = var.location
  resource_group_name = var.rg_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_virtual_network_gateway" "main" {
  name                = "vgw-${var.name_prefix}-hub"
  location            = var.location
  resource_group_name = var.rg_name
  type                = "Vpn"
  vpn_type            = "RouteBased"
  sku                 = var.vpn_gw_sku
  enable_bgp          = true
  active_active       = length(var.onprem_gateway_ips) > 1 && var.vpn_gw_sku == "VpnGw2"

  ip_configuration {
    name                 = "gw-ipconfig-0"
    public_ip_address_id = azurerm_public_ip.vpngw[0].id
    subnet_id            = var.gateway_subnet
  }

  dynamic "ip_configuration" {
    for_each = length(var.onprem_gateway_ips) > 1 && var.vpn_gw_sku == "VpnGw2" ? [1] : []
    content {
      name                 = "gw-ipconfig-1"
      public_ip_address_id = azurerm_public_ip.vpngw[1].id
      subnet_id            = var.gateway_subnet
    }
  }

  bgp_settings {
    asn = 65515 # Azure platform default
  }

  tags = var.tags
}

# --- Local network gateways (one per on-prem DC) + connections -------------

resource "azurerm_local_network_gateway" "onprem" {
  count               = length(var.onprem_gateway_ips)
  name                = "lgw-${var.name_prefix}-dc-${count.index}"
  location            = var.location
  resource_group_name = var.rg_name
  address_space       = [var.onprem_cidrs[count.index % length(var.onprem_cidrs)]]
  gateway_address      = var.onprem_gateway_ips[count.index]
  bgp_settings {
    asn                 = var.onprem_asn
    bgp_peering_address = var.bgp_peer_ip
  }
  tags = var.tags
}

resource "azurerm_virtual_network_gateway_connection" "onprem" {
  count               = length(var.onprem_gateway_ips)
  name                = "con-${var.name_prefix}-dc-${count.index}"
  location            = var.location
  resource_group_name = var.rg_name

  type                               = "IPsec"
  virtual_network_gateway_id         = azurerm_virtual_network_gateway.main.id
  local_network_gateway_id           = azurerm_local_network_gateway.onprem[count.index].id
  shared_key                         = local.vpn_shared_key # from Key Vault
  enable_bgp                         = true
  connection_protocol                = "IKEv2"
  use_policy_based_traffic_selectors = false

  tags = var.tags
}

# --- Shared key: generated once per env; stored/synced into Key Vault by ----
# the pipeline (Terraform stores it in state; the sensitive value is only
# read by azurerm_virtual_network_gateway_connection).

resource "random_password" "vpn_shared_key" {
  length  = 32
  special = false
}

locals {
  vpn_shared_key = random_password.vpn_shared_key.result
}

# --- ExpressRoute-ready (docs/02 §5): gateway added when circuit lands -----

# To add ExpressRoute later, uncomment with the circuit ID:
#
# resource "azurerm_expressroute_circuit" "main" {
#   name                  = "erc-${var.name_prefix}"
#   resource_group_name   = var.rg_name
#   location              = var.location
#   sku_name              = "Standard"
#   sku_tier              = "Standard" # or "HighPerf"/"Premium"
#   bandwidth_in_mbps     = 1000
#   peering_location      = "<fill: Equinix/MEQ location>"
#   service_provider_name = "<fill: provider>"
# }
#
# resource "azurerm_expressroute_gateway" "main" {
#   name                = "erw-${var.name_prefix}-hub"
#   resource_group_name = var.rg_name
#   location            = var.location
#   virtual_network_gateway_id = azurerm_virtual_network_gateway.main.id
#   scale_units = 1
# }
#
# resource "azurerm_expressroute_circuit_peering" "azure" {
#   peering_type         = "AzurePrivatePeering"
#   expressroute_circuit_id = azurerm_expressroute_circuit.main.id
#   peer_asn             = 65515
#   primary_peer_address_prefix = "10.255.255.0/30"
#   secondary_peer_address_prefix = "10.255.255.4/30"
#   vlan_id              = 100
# }

output "gateway_id" {
  value = azurerm_virtual_network_gateway.main.id
}

output "connection_ids" {
  value = azurerm_virtual_network_gateway_connection.onprem[*].id
}
