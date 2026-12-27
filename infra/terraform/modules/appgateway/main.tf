# ---------------------------------------------------------------------------
# appgateway module — Application Gateway WAF v2, the customer-facing public
# frontend (docs/02 §7): internet terminates here, never on a workload.
# The public DNS record (modules/dns) points at this gateway's static IP.
#
# TLS — two modes, both read by the gateway through a user-assigned identity:
#   tls_secret_id = ""   (default) self-signed cert in a module-owned KV
#   tls_secret_id set    an existing KV secret holding a base64-encoded,
#                        password-less PFX (e.g. Let's Encrypt, exported from
#                        cert-manager) together with its key_vault_id.
# The public DNS label (dns_label) lives on the gateway's own public IP, so
# the FQDN follows the gateway instead of the ingress Load Balancer.
#
# Routing ownership:
#   manage_routing = true  (default) platform-owned listeners/rules:
#                          80 -> 443 redirect, 443 -> backend pool + /healthz probe
#   manage_routing = false AGIC owns the config from K8s Ingress objects
#                          (deploy_agic at the root — docs/03)
# ---------------------------------------------------------------------------

terraform {
  required_providers {
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "subnet_id" { type = string }

variable "hostname" {
  type        = string
  default     = "www.example.com"
  description = "Public hostname served by the 443 listener (CN of the TLS cert)."
}

resource "time_sleep" "kv_secrets_user" {
  create_duration = "60s"
  triggers = {
    role_assignment_id = azurerm_role_assignment.kv_secrets_user.id
  }
}

variable "capacity" {
  type        = number
  default     = 1
  description = "WAF_v2 capacity units (fixed ~$0.25/hr + per-unit — docs/08)."
}

variable "backend_addresses" {
  type        = list(string)
  default     = []
  description = "Private IPs behind the gateway (e.g. VMSS internal LB). Empty = 502 until wired."
}

variable "backend_fqdns" {
  type        = list(string)
  default     = []
  description = "Backend hostnames, such as an App Service default hostname."
}

variable "backend_port" {
  type        = number
  default     = 80
  description = "Backend service port."
}

variable "backend_protocol" {
  type    = string
  default = "Http"
}

variable "pick_host_name_from_backend_address" {
  type    = bool
  default = false
}

variable "probe_host" {
  type    = string
  default = ""
}

variable "probe_protocol" {
  type    = string
  default = "Http"
}

variable "probe_path" {
  type        = string
  default     = "/healthz"
  description = "Health probe path on the backend (voting app probes /, sample app /healthz)."
}

variable "backend_host_name" {
  type        = string
  default     = ""
  description = "Host header override sent to the backend (the ingress virtual host). Empty = no override."
}

variable "dns_label" {
  type        = string
  default     = ""
  description = "Azure DNS label on the gateway public IP -> <label>.<region>.cloudapp.azure.com. Empty = no label."
}

variable "tls_secret_id" {
  type        = string
  default     = ""
  description = "Resource id of the Key Vault secret holding a base64-encoded, password-less PFX (ARM id or secret name). Empty = module-owned self-signed cert."
}

variable "key_vault_id" {
  type        = string
  default     = ""
  description = "Id of the Key Vault that holds tls_secret_id. Required when tls_secret_id is set."
}

locals {
  use_external_tls = var.tls_secret_id != ""
  # whichever vault holds the cert the gateway must read
  tls_kv_id = local.use_external_tls ? var.key_vault_id : try(azurerm_key_vault.tls[0].id, "")

  # azurerm wants the KEY VAULT DATA-PLANE URI (https://<vault>.vault.azure.net/
  # secrets/<name>[/<version>]), not an ARM resource id — passing the ARM id
  # fails with "expected 2 or 3 path segments". Deliberately VERSIONLESS: the
  # Let's Encrypt certs rotate every ~60 days, so a pinned version would leave
  # the gateway serving an expired certificate after renewal.
  external_secret_uri = local.use_external_tls ? "https://${basename(var.key_vault_id)}.vault.azure.net/secrets/${basename(var.tls_secret_id)}" : ""
  ssl_secret_id       = local.use_external_tls ? local.external_secret_uri : try(azurerm_key_vault_certificate.tls[0].secret_id, "")

  # probe/host precedence: explicit probe host > backend host header > listener hostname
  effective_probe_host = var.probe_host != "" ? var.probe_host : (var.backend_host_name != "" ? var.backend_host_name : var.hostname)
}

variable "manage_routing" {
  type        = bool
  default     = true
  description = "false = AGIC owns listeners/rules (deploy_agic)."
}

data "azurerm_client_config" "current" {}

# --- Static public IP (the address the DNS A record points at) ---------------

resource "azurerm_public_ip" "gw" {
  name                = "pip-${var.name_prefix}-appgw"
  location            = var.location
  resource_group_name = var.rg_name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"] # zone-redundant edge
  # the public hostname follows this address (moved here from the ingress LB)
  domain_name_label = var.dns_label != "" ? var.dns_label : null
  tags              = var.tags
}

# --- TLS stack ----------------------------------------------------------------
# Always created even when AGIC owns the routing: it is ~free, and the cert
# is ready the day the platform rules take the gateway back.
# Skipped entirely when an external cert (tls_secret_id) is supplied.

resource "azurerm_key_vault" "tls" {
  count = local.use_external_tls ? 0 : 1

  name                       = "kv-${var.name_prefix}-appgw" # 3-24 alnum
  location                   = var.location
  resource_group_name        = var.rg_name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  purge_protection_enabled   = true
  soft_delete_retention_days = 7

  rbac_authorization_enabled = true # azurerm 4.x (was enable_rbac_authorization)
  tags                       = var.tags
}

resource "azurerm_user_assigned_identity" "tls" {
  name                = "id-${var.name_prefix}-appgw"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_key_vault_certificate" "tls" {
  count = local.use_external_tls ? 0 : 1

  name         = "appgw-tls"
  key_vault_id = azurerm_key_vault.tls[0].id

  certificate_policy {
    issuer_parameters {
      name = "Self" # replace with CA/Unknown + uploaded cert in prod if required
    }

    key_properties {
      exportable = true
      key_size   = 2048
      key_type   = "RSA"
      reuse_key  = true
    }

    secret_properties {
      content_type = "application/x-pkcs12"
    }

    x509_certificate_properties {
      subject            = "CN=${var.hostname != "" ? var.hostname : "localhost"}"
      key_usage          = ["digitalSignature", "keyEncipherment"]
      validity_in_months = 12
    }

    lifetime_action {
      action {
        action_type = "AutoRenew"
      }
      trigger {
        lifetime_percentage = 80
      }
    }
  }

  # cert create is a data-plane op on an RBAC vault — role first
  depends_on = [time_sleep.kv_certificates_officer]
}

# Same pattern as modules/security: the deploying identity needs a data-plane
# role or azurerm_key_vault_certificate fails on an RBAC-enabled vault.
# (allow ~1 min for AAD propagation before the first cert create succeeds)
resource "azurerm_role_assignment" "kv_certificates_officer" {
  count = local.use_external_tls ? 0 : 1

  scope                = azurerm_key_vault.tls[0].id
  role_definition_name = "Key Vault Certificates Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "time_sleep" "kv_certificates_officer" {
  count = local.use_external_tls ? 0 : 1

  create_duration = "60s"
  triggers = {
    role_assignment_id = azurerm_role_assignment.kv_certificates_officer[0].id
  }
}

# App Gateway reads the cert secret at gateway-create time — this role must
# exist BEFORE the gateway resource (explicit depends_on below). Scope follows
# whichever vault holds the certificate (module-owned or external).
resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = local.tls_kv_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.tls.principal_id
  principal_type       = "ServicePrincipal"
}

# --- WAF policy ----------------------------------------------------------------
# Azure retired the gateway-embedded `waf_configuration`
# (ApplicationGatewayWafConfigurationDeprecated): the OWASP CRS rules now live
# in a standalone policy associated by id. One module-owned policy per gateway
# (policies are free — only the WAF_v2 capacity units cost money), same
# settings the inline block used: Prevention mode, OWASP 3.2, body inspection.

resource "azurerm_web_application_firewall_policy" "waf" {
  name                = "waf-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags

  policy_settings {
    enabled = true
    mode    = "Prevention"
  }

  managed_rules {
    managed_rule_set {
      type    = "OWASP"
      version = "3.2"
    }
  }
}

# --- The gateway --------------------------------------------------------------

resource "azurerm_application_gateway" "gw" {
  name                = "agw-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  zones               = ["1", "2", "3"]
  tags                = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.tls.id]
  }

  sku {
    name     = "WAF_v2"
    tier     = "WAF_v2"
    capacity = var.capacity
  }

  # App GW persistence / platform egress must be allowed by the firewall
  # (docs/02 §5) — the subnet carries a 0.0.0.0/0 UDR to Azure Firewall.
  gateway_ip_configuration {
    name      = "default"
    subnet_id = var.subnet_id
  }

  frontend_ip_configuration {
    name                 = "public"
    public_ip_address_id = azurerm_public_ip.gw.id
  }

  # WAF policy (see below) — Azure retired inline `waf_configuration`
  # (ApplicationGatewayWafConfigurationDeprecated), so the OWASP/CRS rules
  # live in a standalone policy attached by id.
  firewall_policy_id = azurerm_web_application_firewall_policy.waf.id

  http2_enabled = true

  # ---- platform-managed routing (skipped when AGIC owns the gateway) -------
  dynamic "frontend_port" {
    for_each = var.manage_routing ? [80, 443] : []
    content {
      name = frontend_port.value == 80 ? "http" : "https"
      port = frontend_port.value
    }
  }

  dynamic "ssl_certificate" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                = "tls"
      key_vault_secret_id = local.ssl_secret_id
    }
  }

  dynamic "probe" {
    for_each = var.manage_routing ? [1] : []
    content {
      name     = "health"
      host     = local.effective_probe_host
      path     = var.probe_path
      protocol = var.probe_protocol
      interval = 30
      timeout  = 30
      # default healthy statuses = 200-399
      unhealthy_threshold = 3
    }
  }

  dynamic "backend_address_pool" {
    for_each = var.manage_routing ? [1] : []
    content {
      name         = "default"
      ip_addresses = var.backend_addresses
      fqdns        = var.backend_fqdns
    }
  }

  dynamic "backend_http_settings" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                                = "default"
      port                                = var.backend_port
      protocol                            = var.backend_protocol
      pick_host_name_from_backend_address = var.pick_host_name_from_backend_address
      # route by the public hostname even though the backend address is an IP
      # (the ingress Load Balancer serves both apps behind one address family)
      host_name             = var.backend_host_name != "" ? var.backend_host_name : null
      cookie_based_affinity = "Disabled"
      request_timeout       = 30
      probe_name            = "health"
    }
  }

  dynamic "http_listener" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                           = "http"
      frontend_ip_configuration_name = "public"
      frontend_port_name             = "http"
      protocol                       = "Http"
      # catch-all host: redirects everything to the canonical hostname
    }
  }

  dynamic "http_listener" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                           = "https"
      frontend_ip_configuration_name = "public"
      frontend_port_name             = "https"
      protocol                       = "Https"
      host_name                      = var.hostname != "" ? var.hostname : null
      require_sni                    = var.hostname != ""
      ssl_certificate_name           = "tls"
    }
  }

  dynamic "redirect_configuration" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                 = "to-https"
      redirect_type        = "Permanent"
      target_url           = var.hostname != "" ? "https://${var.hostname}" : "https://${azurerm_public_ip.gw.ip_address}"
      include_path         = true
      include_query_string = true
    }
  }

  dynamic "request_routing_rule" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                        = "redirect-http"
      rule_type                   = "Basic"
      http_listener_name          = "http"
      redirect_configuration_name = "to-https"
      priority                    = 10
    }
  }

  dynamic "request_routing_rule" {
    for_each = var.manage_routing ? [1] : []
    content {
      name                       = "to-backend"
      rule_type                  = "Basic"
      http_listener_name         = "https"
      backend_address_pool_name  = "default"
      backend_http_settings_name = "default"
      priority                   = 20
    }
  }

  # the gateway fetches the KV secret while provisioning — role first
  depends_on = [time_sleep.kv_secrets_user]
}

# --- Outputs ------------------------------------------------------------------

output "id" {
  value = azurerm_application_gateway.gw.id
}

output "name" {
  value = azurerm_application_gateway.gw.name
}

output "public_ip" {
  value = azurerm_public_ip.gw.ip_address
}

output "public_ip_id" {
  value = azurerm_public_ip.gw.id
}

output "hostname" {
  value = var.hostname
}

output "fqdn" {
  value = var.dns_label != "" ? "${var.dns_label}.${var.location}.cloudapp.azure.com" : null
}

output "identity_principal_id" {
  value = azurerm_user_assigned_identity.tls.principal_id
}
