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

  # Public frontend: the A record is derived from the zone + hostname so the
  # dns module never has to know about the gateway (no dns <-> appgw cycle).
  appgw_hostname = coalesce(var.appgw_hostname, "www.${var.dns_zone_name}")
  # record name relative to the apex ('' = apex record)
  appgw_dns_name = local.appgw_hostname == var.dns_zone_name ? "" : trimsuffix(local.appgw_hostname, ".${var.dns_zone_name}")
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

  name_prefix    = local.name_prefix
  location       = var.location
  rg_name        = azurerm_resource_group.spoke.name
  tags           = local.base_tags
  vnet_id        = module.network.spoke_vnet_id
  node_subnet_id = module.network.spoke_subnet_ids["aks-nodes"]
  pod_cidr       = var.pod_overlay_cidr
  # userDefinedRouting only valid when a firewall supplies the default route
  deploy_firewall  = var.deploy_firewall
  node_count       = var.aks_node_count
  vm_size          = var.aks_vm_size
  acr_id           = module.security.acr_id
  key_vault_id     = module.security.key_vault_id
  log_analytics_id = module.monitoring.log_analytics_workspace_id
  aad_tenant_id    = data.azurerm_client_config.current.tenant_id
  # previously never passed -> no AAD admin group with local accounts disabled
  admin_group_object_ids = var.admin_group_object_ids

  # AGIC (docs/03 §2): only when the gateway exists AND AGIC is the chosen
  # routing owner — the module drops its platform rules accordingly.
  deploy_agic     = var.deploy_agic
  appgw_id        = try(module.appgateway[0].id, null)
  appgw_subnet_id = module.network.spoke_subnet_ids["appgw"]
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

# --- 9. Public frontend (docs/02 §6/§7) ------------------------------------
# The only address a customer's resolver ever learns: DNS A record -> this
# gateway's static IP. Nothing behind it carries a public IP.

module "appgateway" {
  count  = var.deploy_appgw ? 1 : 0
  source = "../modules/appgateway"

  name_prefix = local.name_prefix
  location    = var.location
  rg_name     = azurerm_resource_group.spoke.name
  tags        = local.base_tags
  subnet_id   = module.network.spoke_subnet_ids["appgw"]

  hostname = local.appgw_hostname
  capacity = var.appgw_capacity

  # One routing owner per gateway: AGIC when enabled (it rewrites listeners,
  # rules and certs from Ingress objects), otherwise the platform rules.
  manage_routing = !var.deploy_agic

  # Rehost path: the VMSS internal LB is the backend. try() keeps this an
  # empty pool when the vmss option is off (502 until a backend is wired).
  backend_addresses = try([module.vmss[0].ilb_private_ip], [])
  backend_port      = 8080
}

module "dns" {
  count  = var.deploy_dns ? 1 : 0
  source = "../modules/dns"

  # hub RG: DNS lives with the other shared name services (docs/02 §6 puts
  # the DNS Private Resolver here too)
  rg_name   = azurerm_resource_group.hub.name
  tags      = local.base_tags
  zone_name = var.dns_zone_name

  # A record -> gateway IP. try() yields no records when the gateway is off,
  # so the zone still deploys and can be delegated independently (docs/02 §6).
  records = [
    for ip in try([module.appgateway[0].public_ip], []) : {
      name    = local.appgw_dns_name
      ttl     = 300 # lower before cutover so a rollback DNS flip is quick (docs/06 §4)
      records = [ip]
    }
  ]
}
