# ---------------------------------------------------------------------------
# Root module — composes the landing zone.
# Order: resource group → monitoring → security → network → firewall →
#        connectivity → compute options (gated by var.compute_options)
# ---------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}-${var.environment}"
  base_tags = merge(var.tags, {
    environment = var.environment
    region      = var.location == "malaysiawest" ? "Southeast Asia" : var.location
    location    = var.location == "malaysiawest" ? "Malaysia" : var.location
  })

  # App Service name is deterministic (app-<prefix>-web), so the APIM backend
  # URL can come from naming alone — that keeps apim -> appservice a one-way
  # dependency (appservice still consumes apim's egress IPs for its allow rule).
  appsvc_hostname = "app-${local.name_prefix}-web.azurewebsites.net"
  apim_backend_url = var.environment == "sandbox" && var.compute_options.containerapps && var.container_image != "" ? "https://${module.containerapps[0].app_fqdn}" : (
    var.compute_options.appservice ? "https://${local.appsvc_hostname}" : ""
  )

  # Public frontend: the A record is derived from the zone + hostname so the
  # dns module never has to know about the gateway (no dns <-> appgw cycle).
  appgw_hostname = var.appgw_hostname != null ? var.appgw_hostname : "www.${var.dns_zone_name}"
  # record name relative to the apex ('' = apex record)
  appgw_dns_name   = local.appgw_hostname == var.dns_zone_name ? "" : trimsuffix(local.appgw_hostname, ".${var.dns_zone_name}")
  aks_app_dns_zone = "${local.name_prefix}.internal"
  aks_app_hostname = "sample-app.${local.aks_app_dns_zone}"
  aks_public_hostname = var.deploy_aks_public_ingress ? (
    var.deploy_dns && var.dns_zone_name != "example.com" && var.dns_zone_name != "" ?
    "${var.aks_public_ingress_subdomain}.${var.dns_zone_name}" :
    (var.aks_public_dns_label != "" ? "${var.aks_public_dns_label}.${var.location}.cloudapp.azure.com" : "")
  ) : ""

  sandbox_resource_group_names = {
    hub        = "rg-${local.name_prefix}-hub"
    spoke      = "rg-${local.name_prefix}-spoke"
    security   = "rg-${local.name_prefix}-security"
    monitoring = "rg-${local.name_prefix}-monitoring"
  }

  hub_rg_name        = var.environment == "sandbox" ? data.azurerm_resource_group.sandbox["hub"].name : azurerm_resource_group.hub[0].name
  spoke_rg_name      = var.environment == "sandbox" ? data.azurerm_resource_group.sandbox["spoke"].name : azurerm_resource_group.spoke[0].name
  security_rg_name   = var.environment == "sandbox" ? data.azurerm_resource_group.sandbox["security"].name : azurerm_resource_group.security[0].name
  monitoring_rg_name = var.environment == "sandbox" ? data.azurerm_resource_group.sandbox["monitoring"].name : azurerm_resource_group.monitoring[0].name
  spoke_rg_id        = var.environment == "sandbox" ? data.azurerm_resource_group.sandbox["spoke"].id : azurerm_resource_group.spoke[0].id

  # --- SSH: single source of truth for every Linux compute resource --------
  # Resolved once here so any VM / VMSS / AKS module only needs two variables
  # and a future compute option inherits key management for free.
  ssh_admin_username = var.ssh.admin_username
  ssh_public_key     = var.ssh.public_key != null ? var.ssh.public_key : try(tls_private_key.ssh[0].public_key_openssh, null)
}

data "azurerm_client_config" "current" {}

# Minted only when the operator has not supplied a public key, so a fresh
# environment always comes up with a key somebody actually holds. The private
# half is exported on the sensitive `ssh_private_key` output — grab it straight
# after apply with `terraform output -raw ssh_private_key > key.pem`.
resource "tls_private_key" "ssh" {
  count = var.ssh.public_key == null ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 4096
}

# Each deployment gets a fixed expiry in state so an independent scheduled
# workflow can clean up even if the workflow that applied it is cancelled.
resource "time_static" "sandbox_deployed" {
  count = var.environment == "sandbox" ? 1 : 0

  triggers = {
    deployment_id = var.deployment_id
  }
}

resource "time_offset" "sandbox_expires_at" {
  count        = var.environment == "sandbox" ? 1 : 0
  base_rfc3339 = time_static.sandbox_deployed[0].rfc3339
  # 72 hours: long enough to test a deployment interactively; the scheduled
  # sandbox-cleanup workflow still destroys everything at expiry.
  offset_hours = 72
}

# --- 1. Resource groups ---------------------------------------------------

resource "azurerm_resource_group" "hub" {
  count    = var.environment == "sandbox" ? 0 : 1
  name     = "rg-${local.name_prefix}-hub"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "spoke" {
  count    = var.environment == "sandbox" ? 0 : 1
  name     = "rg-${local.name_prefix}-spoke"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "security" {
  count    = var.environment == "sandbox" ? 0 : 1
  name     = "rg-${local.name_prefix}-security"
  location = var.location
  tags     = local.base_tags
}

resource "azurerm_resource_group" "monitoring" {
  count    = var.environment == "sandbox" ? 0 : 1
  name     = "rg-${local.name_prefix}-monitoring"
  location = var.location
  tags     = local.base_tags
}

data "azurerm_resource_group" "sandbox" {
  for_each = var.environment == "sandbox" ? local.sandbox_resource_group_names : {}

  name = each.value
}

# --- 2. Monitoring (deployed first: everything logs into it) --------------

module "monitoring" {
  source = "../modules/monitoring"

  name_prefix            = local.name_prefix
  location               = var.location
  rg_name                = local.monitoring_rg_name
  tags                   = local.base_tags
  subscription_id        = data.azurerm_client_config.current.subscription_id
  alert_scopes           = ["/subscriptions/${data.azurerm_client_config.current.subscription_id}"]
  firewall_alert_enabled = var.deploy_firewall
  vpn_alert_enabled      = var.deploy_connectivity
}

# --- 3. Security baseline (Key Vault, policies, Defender plans) -----------

module "security" {
  source = "../modules/security"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = local.security_rg_name
  tags             = local.base_tags
  defender_plans   = var.defender_plans
  log_analytics_id = module.monitoring.log_analytics_workspace_id
  spoke_rg_id      = local.spoke_rg_id
  policy_definition_ids = {
    deny_public_nic_ip      = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Authorization/policyDefinitions/deny-public-nic-ip"
    deny_blob_public_access = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Authorization/policyDefinitions/deny-blob-public-access"
    require_tags            = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Authorization/policyDefinitions/require-standard-tags"
  }
}

# The authenticated GitHub Actions principal needs push rights for the sample
# image; this assignment is removed with the sandbox ACR during teardown.
resource "azurerm_role_assignment" "github_acr_push" {
  scope                = module.security.acr_id
  role_definition_name = "AcrPush"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "github_actions_acr_push" {
  count = var.environment == "sandbox" && var.compute_options.aks && var.github_actions_principal_id != "" ? 1 : 0

  scope                            = module.security.acr_id
  role_definition_name             = "AcrPush"
  principal_id                     = var.github_actions_principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "github_actions_acr_reader" {
  count = var.environment == "sandbox" && var.compute_options.aks && var.github_actions_principal_id != "" ? 1 : 0

  scope                            = module.security.acr_id
  role_definition_name             = "Reader"
  principal_id                     = var.github_actions_principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "github_actions_aks_command" {
  count = var.environment == "sandbox" && var.compute_options.aks && var.github_actions_principal_id != "" ? 1 : 0

  scope                            = module.aks[0].cluster_id
  role_definition_name             = "Contributor"
  principal_id                     = var.github_actions_principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "github_actions_app_writer" {
  count = var.environment == "sandbox" && var.compute_options.aks && var.github_actions_principal_id != "" ? 1 : 0

  scope                            = "${module.aks[0].cluster_id}/namespaces/app"
  role_definition_name             = "Azure Kubernetes Service RBAC Writer"
  principal_id                     = var.github_actions_principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

# The GitOps pipeline (argocd-app.yml) installs Argo CD itself, which means
# cluster-scoped resources: namespaces, CRDs, ClusterRoles. Azure RBAC for
# Kubernetes maps this principal's ARM identity into Kubernetes, so — beyond
# the namespace-scoped Writer above (sample-app pipeline) — it needs
# cluster-admin there to bootstrap and operate the Argo CD control plane.
resource "azurerm_role_assignment" "github_actions_aks_cluster_admin" {
  count = var.environment == "sandbox" && var.compute_options.aks && var.github_actions_principal_id != "" ? 1 : 0

  scope                            = module.aks[0].cluster_id
  role_definition_name             = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id                     = var.github_actions_principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

# --- 4. Network (hub + spoke VNets, NSGs, UDRs, WAF) ----------------------

module "network" {
  source = "../modules/network"

  name_prefix   = local.name_prefix
  location      = var.location
  rg_hub_name   = local.hub_rg_name
  rg_spoke_name = local.spoke_rg_name
  tags          = local.base_tags

  hub_cidr   = var.hub_cidr
  spoke_cidr = var.spoke_cidr
  subnets    = var.subnets

  # Azure Firewall always takes the 4th address of its /26 subnet (.4);
  # null when deploy_firewall=false (sandbox) so the UDR route is omitted
  firewall_private_ip     = var.deploy_firewall ? cidrhost(var.subnets.hub_firewall, 4) : null
  appservice_enabled      = var.compute_options.appservice
  aks_public_lb_enabled   = var.compute_options.aks && var.deploy_aks_public_ingress
  aks_public_lb_nodeports = var.aks_public_lb_nodeports
}

# --- 5. Firewall (Premium/Standard + policy) ------------------------------

module "firewall" {
  count  = var.deploy_firewall ? 1 : 0
  source = "../modules/firewall"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = local.hub_rg_name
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
  rg_name        = local.hub_rg_name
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
  rg_name        = local.spoke_rg_name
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
  admin_group_object_ids    = var.admin_group_object_ids
  admin_principal_object_id = data.azurerm_client_config.current.object_id
  sandbox                   = var.environment == "sandbox"

  # Build-time SSH (var.ssh) — nodes get a key we hold, not an AKS discard.
  ssh_admin_username = local.ssh_admin_username
  ssh_public_key     = local.ssh_public_key

  # AGIC (docs/03 §2): only when the gateway exists AND AGIC is the chosen
  # routing owner — the module drops its platform rules accordingly.
  deploy_agic     = var.deploy_agic
  appgw_id        = try(module.appgateway[0].id, null)
  appgw_subnet_id = module.network.spoke_subnet_ids["appgw"]
}

resource "azapi_update_resource" "aks_app_routing" {
  count = var.compute_options.aks ? 1 : 0

  type        = "Microsoft.ContainerService/managedClusters@2026-03-01"
  resource_id = module.aks[0].cluster_id
  body = {
    properties = {
      ingressProfile = {
        gatewayAPI = {
          installation = var.deploy_aks_app_routing ? "Standard" : "Disabled"
        }
        webAppRouting = {
          gatewayAPIImplementations = {
            appRoutingIstio = {
              mode = var.deploy_aks_app_routing ? "Enabled" : "Disabled"
            }
          }
        }
      }
    }
  }
  response_export_values = ["properties.ingressProfile"]

  depends_on = [module.aks]
}

resource "azurerm_private_dns_zone" "aks_app" {
  count = var.deploy_aks_private_app_endpoint ? 1 : 0

  name                = local.aks_app_dns_zone
  resource_group_name = local.hub_rg_name
  tags                = local.base_tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "aks_app" {
  count = var.deploy_aks_private_app_endpoint ? 1 : 0

  name                  = "${local.name_prefix}-aks-app"
  resource_group_name   = local.hub_rg_name
  private_dns_zone_name = azurerm_private_dns_zone.aks_app[0].name
  virtual_network_id    = module.network.spoke_vnet_id
  registration_enabled  = false
}

resource "azurerm_private_dns_a_record" "aks_app" {
  count = var.deploy_aks_private_app_endpoint ? 1 : 0

  name                = "sample-app"
  zone_name           = azurerm_private_dns_zone.aks_app[0].name
  resource_group_name = local.hub_rg_name
  ttl                 = 300
  records             = [var.aks_app_routing_private_ip]
}

module "containerapps" {
  count  = var.compute_options.containerapps ? 1 : 0
  source = "../modules/containerapps"

  name_prefix          = local.name_prefix
  location             = var.location
  rg_name              = local.spoke_rg_name
  tags                 = local.base_tags
  environment          = var.environment
  vnet_id              = module.network.spoke_vnet_id
  cae_subnet           = module.network.spoke_subnet_ids["cae"]
  acr_id               = module.security.acr_id
  key_vault_id         = module.security.key_vault_id
  log_analytics_id     = module.monitoring.log_analytics_workspace_id
  container_image      = var.container_image
  container_port       = var.container_port
  container_probe_path = var.container_probe_path
}

module "appservice" {
  count  = var.compute_options.appservice ? 1 : 0
  source = "../modules/appservice"

  name_prefix              = local.name_prefix
  location                 = var.location
  rg_name                  = local.spoke_rg_name
  tags                     = local.base_tags
  vnet_id                  = module.network.spoke_vnet_id
  appsvc_subnet            = module.network.spoke_subnet_ids["appsvc"]
  allowed_access_subnet_id = module.network.spoke_subnet_ids["appgw"]
  plan_sku                 = var.appsvc_plan_sku
  container_image          = var.container_image
  acr_id                   = module.security.acr_id
  key_vault_id             = module.security.key_vault_id
  log_analytics_id         = module.monitoring.log_analytics_workspace_id

  # APIM egress IPs get an explicit allow rule next to the App Gateway subnet
  # rule — the gateway path must not fight the Deny default (docs/10 §4).
  apim_public_ips        = try(module.apim[0].public_ip_addresses, [])
  allow_apim_service_tag = var.environment == "sandbox" && var.deploy_apim
  deploy_staging_slot    = var.environment != "sandbox"
}

module "vmss" {
  count  = var.compute_options.vmss ? 1 : 0
  source = "../modules/vmss"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = local.spoke_rg_name
  tags             = local.base_tags
  vnet_id          = module.network.spoke_vnet_id
  workload_subnet  = module.network.spoke_subnet_ids["workloads"]
  mgmt_subnet      = module.network.spoke_subnet_ids["mgmt"]
  vm_sku           = var.vm_sku
  key_vault_id     = module.security.key_vault_id
  log_analytics_id = module.monitoring.log_analytics_workspace_id

  # Build-time SSH (var.ssh) — same key as every other Linux host.
  ssh_admin_username = local.ssh_admin_username
  ssh_public_key     = local.ssh_public_key
}

# --- 8. API gateway (docs/10) — APIM fronts the sample app -------------------
# Dependency direction: appservice <- apim (egress allow) is safe because the
# APIM backend URL is derived from naming, not from appservice outputs.

module "apim" {
  count  = var.deploy_apim ? 1 : 0
  source = "../modules/apim"

  name_prefix = local.name_prefix
  location    = var.location
  rg_name     = local.spoke_rg_name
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
  rg_name     = local.spoke_rg_name
  tags        = local.base_tags
  subnet_id   = module.network.spoke_subnet_ids["appgw"]

  hostname = local.appgw_hostname
  capacity = var.appgw_capacity

  # One routing owner per gateway: AGIC when enabled (it rewrites listeners,
  # rules and certs from Ingress objects), otherwise the platform rules.
  manage_routing = !var.deploy_agic

  # Sandbox routes through App Service over the Microsoft.Web service endpoint.
  # Other environments retain the VMSS internal-LB path.
  backend_addresses                   = var.environment == "sandbox" ? [] : try([module.vmss[0].ilb_private_ip], [])
  backend_fqdns                       = var.environment == "sandbox" && var.compute_options.appservice ? [local.appsvc_hostname] : []
  backend_port                        = var.environment == "sandbox" ? 443 : 8080
  backend_protocol                    = var.environment == "sandbox" ? "Https" : "Http"
  pick_host_name_from_backend_address = var.environment == "sandbox"
  probe_host                          = var.environment == "sandbox" ? local.appsvc_hostname : ""
  probe_protocol                      = var.environment == "sandbox" ? "Https" : "Http"

  depends_on = [module.appservice]
}

module "dns" {
  count  = var.deploy_dns ? 1 : 0
  source = "../modules/dns"

  # hub RG: DNS lives with the other shared name services (docs/02 §6 puts
  # the DNS Private Resolver here too)
  rg_name   = local.hub_rg_name
  tags      = local.base_tags
  zone_name = var.dns_zone_name

  # A record -> gateway IP (or AKS ingress LB IP when public AKS ingress is enabled).
  # try() yields no records when neither is set, so the zone still deploys and can be
  # delegated independently (docs/02 §6).
  records = concat(
    [
      for ip in try([module.appgateway[0].public_ip], []) : {
        name    = local.appgw_dns_name
        ttl     = 300 # lower before cutover so a rollback DNS flip is quick (docs/06 §4)
        records = [ip]
      }
    ],
    var.deploy_aks_public_ingress && var.aks_ingress_public_ip != "" ? [
      {
        name    = var.aks_public_ingress_subdomain
        ttl     = 300
        records = [var.aks_ingress_public_ip]
      }
    ] : []
  )
}
