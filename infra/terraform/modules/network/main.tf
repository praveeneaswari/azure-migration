# ---------------------------------------------------------------------------
# network module — hub VNet, spoke VNet, subnets, NSGs, peering (gateway
# transit), route tables forcing egress to the firewall.
# Mirrors docs/02-LLD-Network-Firewall.md §1-3.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_hub_name" { type = string }
variable "rg_spoke_name" { type = string }
variable "tags" { type = map(string) }

variable "hub_cidr" { type = string }
variable "spoke_cidr" { type = string }

variable "subnets" {
  description = "CIDRs keyed by logical name (hub_*, spoke_*)."
  type = object({
    hub_firewall    = string
    hub_gateway     = string
    hub_bastion     = string
    hub_shared      = string
    spoke_appgw     = string
    spoke_aks_nodes = string
    spoke_cae       = string
    spoke_appsvc    = string
    spoke_data      = string
    spoke_mgmt      = string
    spoke_workloads = string
  })
}

variable "firewall_private_ip" {
  description = "Firewall private IP for the default egress UDR; null omits the route (sandbox, no firewall)."
  type        = string
  nullable    = true
  default     = null
}

variable "appservice_enabled" {
  description = "Include the subnet join action required for App Service VNet integration."
  type        = bool
  default     = true
}

variable "aks_public_lb_enabled" {
  description = "Allow public Internet traffic to AKS ingress LoadBalancer NodePorts (used when exposing AKS directly without App Gateway)."
  type        = bool
  default     = false
}

variable "aks_public_lb_nodeports" {
  description = "Pinned HTTP and HTTPS NodePorts exposed on AKS nodes for the public ingress LoadBalancer."
  type        = list(string)
  default     = ["30080", "30443"]
}

# --- VNets ----------------------------------------------------------------

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-${var.name_prefix}-hub"
  location            = var.location
  resource_group_name = var.rg_hub_name
  address_space       = [var.hub_cidr]
  tags                = var.tags
}

resource "azurerm_virtual_network" "spoke" {
  name                = "vnet-${var.name_prefix}-spoke"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  address_space       = [var.spoke_cidr]
  tags                = var.tags
}

# --- Hub subnets (platform-required names are exact) ----------------------

resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet" # exact name required
  resource_group_name  = var.rg_hub_name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.subnets.hub_firewall]
}

resource "azurerm_subnet" "gateway" {
  name                 = "GatewaySubnet" # exact name required
  resource_group_name  = var.rg_hub_name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.subnets.hub_gateway]
}

resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet" # exact name required
  resource_group_name  = var.rg_hub_name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.subnets.hub_bastion]
}

resource "azurerm_subnet" "shared" {
  name                 = "shared-servers"
  resource_group_name  = var.rg_hub_name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.subnets.hub_shared]
}

# --- Spoke subnets --------------------------------------------------------

resource "azurerm_subnet" "appgw" {
  name                 = "appgw"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_appgw]
  service_endpoints    = ["Microsoft.Web"]
}

resource "azurerm_subnet" "aks_nodes" {
  name                 = "aks-nodes"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_aks_nodes]
}

resource "azurerm_subnet" "cae" {
  name                 = "cae"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_cae]

  delegation {
    name = "cae-delegation"
    service_delegation {
      name = "Microsoft.App/environments"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/join/action",
      ]
    }
  }
}

resource "azurerm_subnet" "appsvc" {
  name                 = "appsvc"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_appsvc]

  delegation {
    name = "appsvc-delegation"
    service_delegation {
      name = "Microsoft.Web/serverFarms"
      actions = var.appservice_enabled ? [
        "Microsoft.Network/virtualNetworks/subnets/action",
        "Microsoft.Network/virtualNetworks/subnets/join/action",
        ] : [
        "Microsoft.Network/virtualNetworks/subnets/action",
      ]
    }
  }
}

resource "azurerm_subnet" "data" {
  name                 = "data"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_data]
}

resource "azurerm_subnet" "mgmt" {
  name                 = "mgmt"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_mgmt]
}

resource "azurerm_subnet" "workloads" {
  name                 = "workloads"
  resource_group_name  = var.rg_spoke_name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [var.subnets.spoke_workloads]
}

# --- Peering: hub <-> spoke with gateway + UDR transit --------------------

resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  name                         = "peer-hub-to-spoke"
  resource_group_name          = var.rg_hub_name
  virtual_network_name         = azurerm_virtual_network.hub.name
  remote_virtual_network_id    = azurerm_virtual_network.spoke.id
  allow_gateway_transit        = true
  use_remote_gateways          = false
  allow_forwarded_traffic      = true
  allow_virtual_network_access = true
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  name                         = "peer-spoke-to-hub"
  resource_group_name          = var.rg_spoke_name
  virtual_network_name         = azurerm_virtual_network.spoke.name
  remote_virtual_network_id    = azurerm_virtual_network.hub.id
  allow_gateway_transit        = false
  use_remote_gateways          = false
  allow_forwarded_traffic      = true
  allow_virtual_network_access = true
}

# --- NSGs (docs/02 §3 — default deny, explicit allow) ---------------------

resource "azurerm_network_security_group" "appgw" {
  name                = "nsg-${var.name_prefix}-appgw"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  security_rule {
    name                       = "allow-internet-443-in"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
  security_rule {
    # App Gateway v2 management ports. The SOURCE must be Internet: Azure
    # rejects gateway creation with ApplicationGatewaySubnetInboundTraffic-
    # BlockedByNetworkSecurityGroup when these ports are only open to the
    # AzureLoadBalancer tag (the platform reaches them over public addresses).
    name                       = "allow-appgw-v2-mgmt-in"
    priority                   = 105
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "65200-65535"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-lb-healthprobe-in"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["80", "443"]
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = "*"
  }
  security_rule {
    # port 80 must be open or the 80 -> 443 redirect listener is unreachable
    name                       = "allow-internet-80-in"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-out-to-backends"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["80", "443"]
    source_address_prefix      = "*"
    destination_address_prefix = "VirtualNetwork"
  }
  security_rule {
    name                       = "deny-any-in"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "aks_nodes" {
  name                = "nsg-${var.name_prefix}-aks-nodes"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  security_rule {
    name                       = "allow-ingress-from-appgw"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["80", "443"]
    source_address_prefix      = var.subnets.spoke_appgw
    destination_address_prefix = "*"
  }
  dynamic "security_rule" {
    for_each = var.aks_public_lb_enabled ? [1] : []
    content {
      name              = "allow-internet-ingress-lb-in"
      priority          = 105
      direction         = "Inbound"
      access            = "Allow"
      protocol          = "Tcp"
      source_port_range = "*"
      # The AKS-managed LB rules forward internet traffic to the Service
      # ports (80/443) on the node NICs, not to the NodePorts, so both must
      # be open here. Health probes to the NodePorts come from the
      # AzureLoadBalancer service tag and are allowed by rules 110/116.
      destination_port_ranges    = distinct(concat(["80", "443"], var.aks_public_lb_nodeports))
      source_address_prefix      = "Internet"
      destination_address_prefix = "*"
    }
  }
  security_rule {
    name                       = "allow-lb-and-kubelet-in"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["443", "10250", "10255"]
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = "*"
  }
  security_rule {
    # AKS control plane -> node traffic is VNet-sourced; without this the
    # priority-4096 deny shadows Azure's default AllowVNetInBound.
    name                       = "allow-vnet-controlplane-in"
    priority                   = 115
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }
  security_rule {
    # LoadBalancer Services probe arbitrary node ports, not just 443
    name                       = "allow-lb-nodeport-in"
    priority                   = 116
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "30000-32767"
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-hub-tooling-in"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.subnets.hub_shared
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "deny-any-in"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-vnet-east-west-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "VirtualNetwork"
  }
  security_rule {
    name                       = "allow-egress-via-firewall-out"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["53", "80", "443"]
    source_address_prefix      = "*"
    destination_address_prefix = "Internet"
  }
}

resource "azurerm_network_security_group" "data" {
  name                = "nsg-${var.name_prefix}-data"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  security_rule {
    name                       = "allow-workload-data-in"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["443", "1433", "3306", "5432", "6379"]
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "deny-any-in"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-vnet-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "VirtualNetwork"
  }
}

resource "azurerm_network_security_group" "mgmt" {
  name                = "nsg-${var.name_prefix}-mgmt"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  security_rule {
    name                       = "allow-bastion-only-in"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "3389"]
    source_address_prefix      = var.subnets.hub_bastion
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-hub-mgmt-in"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "3389", "5985", "5986"]
    source_address_prefix      = var.subnets.hub_shared
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "deny-any-in"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-egress-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["53", "80", "443", "1433", "3306"]
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

# workloads NSG: same shape as mgmt but allows app ingress from front ends
resource "azurerm_network_security_group" "workloads" {
  name                = "nsg-${var.name_prefix}-workloads"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  security_rule {
    name                       = "allow-bastion-only-in"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "3389"]
    source_address_prefix      = var.subnets.hub_bastion
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-app-ingress-in"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "8080"
    source_address_prefixes    = [var.subnets.spoke_appgw, var.subnets.spoke_aks_nodes, var.subnets.spoke_cae]
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "deny-any-in"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "allow-egress-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["53", "80", "443", "1433", "3306"]
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

# --- NSG associations -----------------------------------------------------

resource "azurerm_subnet_network_security_group_association" "appgw" {
  subnet_id                 = azurerm_subnet.appgw.id
  network_security_group_id = azurerm_network_security_group.appgw.id
}

resource "azurerm_subnet_network_security_group_association" "aks_nodes" {
  subnet_id                 = azurerm_subnet.aks_nodes.id
  network_security_group_id = azurerm_network_security_group.aks_nodes.id
}

resource "azurerm_subnet_network_security_group_association" "data" {
  subnet_id                 = azurerm_subnet.data.id
  network_security_group_id = azurerm_network_security_group.data.id
}

resource "azurerm_subnet_network_security_group_association" "mgmt" {
  subnet_id                 = azurerm_subnet.mgmt.id
  network_security_group_id = azurerm_network_security_group.mgmt.id
}

resource "azurerm_subnet_network_security_group_association" "workloads" {
  subnet_id                 = azurerm_subnet.workloads.id
  network_security_group_id = azurerm_network_security_group.workloads.id
}

resource "azurerm_subnet_network_security_group_association" "shared" {
  subnet_id                 = azurerm_subnet.shared.id
  network_security_group_id = azurerm_network_security_group.mgmt.id
}

# --- Route table: default egress -> firewall (docs/02 §7) -----------------
# When firewall_private_ip is null (sandbox, deploy_firewall=false) no default
# route is created — egress goes direct, NSGs still enforce (SANDBOX.md).

resource "azurerm_route_table" "spoke_egress" {
  name                = "rt-${var.name_prefix}-spoke-egress"
  location            = var.location
  resource_group_name = var.rg_spoke_name
  tags                = var.tags

  # azurerm 4.x: renamed — false = do NOT propagate on-prem BGP routes here
  bgp_route_propagation_enabled = false

  dynamic "route" {
    for_each = var.firewall_private_ip != null ? [1] : []
    content {
      name                   = "default-to-firewall"
      address_prefix         = "0.0.0.0/0"
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = var.firewall_private_ip
    }
  }
}

# On-prem prefixes go to the gateway (BGP overrides via disable=false route
# table on gateway subnet — handled in connectivity module).

resource "azurerm_subnet_route_table_association" "spoke_appgw" {
  subnet_id      = azurerm_subnet.appgw.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_aks" {
  subnet_id      = azurerm_subnet.aks_nodes.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_cae" {
  subnet_id      = azurerm_subnet.cae.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_appsvc" {
  subnet_id      = azurerm_subnet.appsvc.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_data" {
  subnet_id      = azurerm_subnet.data.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_workloads" {
  subnet_id      = azurerm_subnet.workloads.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

resource "azurerm_subnet_route_table_association" "spoke_mgmt" {
  subnet_id      = azurerm_subnet.mgmt.id
  route_table_id = azurerm_route_table.spoke_egress.id
}

# --- Outputs --------------------------------------------------------------

output "hub_vnet_id" {
  value = azurerm_virtual_network.hub.id
}

output "spoke_vnet_id" {
  value = azurerm_virtual_network.spoke.id
}

output "hub_subnet_ids" {
  value = {
    AzureFirewallSubnet = azurerm_subnet.firewall.id
    GatewaySubnet       = azurerm_subnet.gateway.id
    AzureBastionSubnet  = azurerm_subnet.bastion.id
    shared-servers      = azurerm_subnet.shared.id
  }
}

output "spoke_subnet_ids" {
  value = {
    appgw     = azurerm_subnet.appgw.id
    aks-nodes = azurerm_subnet.aks_nodes.id
    cae       = azurerm_subnet.cae.id
    appsvc    = azurerm_subnet.appsvc.id
    data      = azurerm_subnet.data.id
    mgmt      = azurerm_subnet.mgmt.id
    workloads = azurerm_subnet.workloads.id
  }
}
