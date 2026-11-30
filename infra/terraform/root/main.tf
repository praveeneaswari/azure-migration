# ---------------------------------------------------------------------------
# Root module — composes the landing zone.
# Order: resource group → monitoring → security → network → firewall →
#        connectivity → compute options (gated by var.compute_options)
# ---------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}-${var.environment}"
  base_tags = merge(var.tags, {
    environment = var.environment
    region      = var.location
  })

  # App Service name is deterministic (app-<prefix>-web), so the APIM backend
  # URL can come from naming alone — that keeps apim -> appservice a one-way
  # dependency (appservice still consumes apim's egress IPs for its allow rule).
  appsvc_hostname  = "app-${local.name_prefix}-web.azurewebsites.net"
  apim_backend_url = var.compute_options.appservice ? "https://${local.appsvc_hostname}" : ""
}

data "azurerm_client_config" "current" {}

# --- 1. Resource groups ---------------------------------------------------

resource "azurerm_resource_group" "hub" {
  name     = "rg-${local.name_prefix}-hub"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "spoke" {
  name     = "rg-${local.name_prefix}-spoke"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "security" {
  name     = "rg-${local.name_prefix}-security"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "monitoring" {
  name     = "rg-${local.name_prefix}-monitoring"
  location = var.location
  tags     = local.base_tags
}

# --- 2. Monitoring (deployed first: everything logs into it) --------------

module "monitoring" {
  source = "../modules/monitoring"

  name_prefix     = local.name_prefix
  location        = var.location
  rg_name         = azurerm_resource_group.monitoring.name
  tags            = local.base_tags
  subscription_id = data.azurerm_client_config.current.subscription_id
  alert_scopes    = ["/subscriptions/${data.azurerm_client_config.current.subscription_id}"]
}

# --- 3. Security baseline (Key Vault, policies, Defender plans) -----------

module "security" {
  source = "../modules/security"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = azurerm_resource_group.security.name
  tags             = local.base_tags
  defender_plans   = var.defender_plans
  log_analytics_id = module.monitoring.log_analytics_workspace_id
  spoke_rg_id      = azurerm_resource_group.spoke.id
}

# --- 4. Network (hub + spoke VNets, NSGs, UDRs, WAF) ----------------------

module "network" {
  source = "../modules/network"

  name_prefix   = local.name_prefix
  location      = var.location
  rg_hub_name   = azurerm_resource_group.hub.name
  rg_spoke_name = azurerm_resource_group.spoke.name
  tags          = local.base_tags

  hub_cidr   = var.hub_cidr
  spoke_cidr = var.spoke_cidr
  subnets    = var.subnets

  # Azure Firewall always takes the 4th address of its /26 subnet (.4);
  # null when deploy_firewall=false (sandbox) so the UDR route is omitted
  firewall_private_ip = var.deploy_firewall ? cidrhost(var.subnets.hub_firewall, 4) : null
}

# --- 5. Firewall (Premium/Standard + policy) ------------------------------

module "firewall" {
  count  = var.deploy_firewall ? 1 : 0
  source = "../modules/firewall"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = azurerm_resource_group.hub.name
  tags             = local.base_tags
  hub_vnet_id      = module.network.hub_vnet_id
  firewall_subnet  = module.network.hub_subnet_ids["AzureFirewallSubnet"]
  sku              = var.firewall_sku
  log_analytics_id = module.monitoring.log_analytics_workspace_id

  spoke_address_spaces = [var.spoke_cidr]
  hub_address_space    = var.hub_cidr
  onprem_cidrs         = var.onprem_cidrs
}

# --- 6. Connectivity (S2S VPN now, ExpressRoute-ready) --------------------

module "connectivity" {
  count  = var.deploy_connectivity ? 1 : 0
  source = "../modules/connectivity"

  name_prefix    = local.name_prefix
  location       = var.location
  rg_name        = azurerm_resource_group.hub.name
  tags           = local.base_tags
  hub_vnet_id    = module.network.hub_vnet_id
  gateway_subnet = module.network.hub_subnet_ids["GatewaySubnet"]
  mode           = var.connectivity_mode
  vpn_gw_sku     = var.vpn_gw_sku
  onprem_cidrs   = var.onprem_cidrs
  onprem_asn     = var.onprem_asn
  key_vault_id   = module.security.key_vault_id
}

# --- 7. Compute options (gated — docs/03) ---------------------------------

module "aks" {
  count  = var.compute_options.aks ? 1 : 0
  source = "../modules/aks"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = azurerm_resource_group.spoke.name
  tags             = local.base_tags
  vnet_id          = module.network.spoke_vnet_id
  node_subnet_id   = module.network.spoke_subnet_ids["aks-nodes"]
  pod_cidr         = var.pod_overlay_cidr
  node_count       = var.aks_node_count
  vm_size          = var.aks_vm_size
  acr_id           = module.security.acr_id
  key_vault_id     = module.security.key_vault_id
  log_analytics_id = module.monitoring.log_analytics_workspace_id
  aad_tenant_id    = data.azurerm_client_config.current.tenant_id
}

module "containerapps" {
  count  = var.compute_options.containerapps ? 1 : 0
  source = "../modules/containerapps"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = azurerm_resource_group.spoke.name
  tags             = local.base_tags
  environment      = var.environment
  vnet_id          = module.network.spoke_vnet_id
  cae_subnet       = module.network.spoke_subnet_ids["cae"]
  acr_id           = module.security.acr_id
  key_vault_id     = module.security.key_vault_id
  log_analytics_id = module.monitoring.log_analytics_workspace_id
}

module "appservice" {
  count  = var.compute_options.appservice ? 1 : 0
  source = "../modules/appservice"

  name_prefix              = local.name_prefix
  location                 = var.location
  rg_name                  = azurerm_resource_group.spoke.name
  tags                     = local.base_tags
  vnet_id                  = module.network.spoke_vnet_id
  appsvc_subnet            = module.network.spoke_subnet_ids["appsvc"]
  allowed_access_subnet_id = module.network.spoke_subnet_ids["appgw"]
  plan_sku                 = var.appsvc_plan_sku
  acr_id                   = module.security.acr_id
  key_vault_id             = module.security.key_vault_id
  log_analytics_id         = module.monitoring.log_analytics_workspace_id

  # APIM egress IPs get an explicit allow rule next to the App Gateway subnet
  # rule — the gateway path must not fight the Deny default (docs/10 §4).
  apim_public_ips = try(module.apim[0].public_ip_addresses, [])
}

module "vmss" {
  count  = var.compute_options.vmss ? 1 : 0
  source = "../modules/vmss"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = azurerm_resource_group.spoke.name
  tags             = local.base_tags
  vnet_id          = module.network.spoke_vnet_id
  workload_subnet  = module.network.spoke_subnet_ids["workloads"]
  mgmt_subnet      = module.network.spoke_subnet_ids["mgmt"]
  vm_sku           = var.vm_sku
  key_vault_id     = module.security.key_vault_id
  log_analytics_id = module.monitoring.log_analytics_workspace_id
}

# --- 8. API gateway (docs/10) — APIM fronts the sample app -------------------
# Dependency direction: appservice <- apim (egress allow) is safe because the
# APIM backend URL is derived from naming, not from appservice outputs.

module "apim" {
  count  = var.deploy_apim ? 1 : 0
  source = "../modules/apim"

  name_prefix = local.name_prefix
  location    = var.location
  rg_name     = azurerm_resource_group.spoke.name
  tags        = local.base_tags

  sku      = var.apim_sku
  capacity = var.apim_capacity

  backend_url = local.apim_backend_url

  app_insights_instrumentation_key = module.monitoring.app_insights_instrumentation_key
  log_analytics_id                 = module.monitoring.log_analytics_workspace_id
}
