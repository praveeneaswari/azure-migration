# ---------------------------------------------------------------------------
# appgateway module — Application Gateway WAF v2, the customer-facing public
# frontend (docs/02 §7): internet terminates here, never on a workload.
# The public DNS record (modules/dns) points at this gateway's static IP.
#
# TLS: self-signed cert created in a module-owned Key Vault (RBAC), read by
# the gateway via a user-assigned identity — swap in a CA-signed cert by
# replacing the KV certificate (docs/02 §7).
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
  tags                = var.tags
}

# --- TLS stack (module-owned KV) --------------------------------------------
# Always created even when AGIC owns the routing: it is ~free, and the cert
# is ready the day the platform rules take the gateway back.

resource "azurerm_key_vault" "tls" {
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
  name         = "appgw-tls"
  key_vault_id = azurerm_key_vault.tls.id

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
  scope                = azurerm_key_vault.tls.id
  role_definition_name = "Key Vault Certificates Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "time_sleep" "kv_certificates_officer" {
  create_duration = "60s"
  triggers = {
    role_assignment_id = azurerm_role_assignment.kv_certificates_officer.id
  }
}

# App Gateway reads the cert secret at gateway-create time — this role must
# exist BEFORE the gateway resource (explicit depends_on below).
resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = azurerm_key_vault.tls.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.tls.principal_id
  principal_type       = "ServicePrincipal"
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

  # Inline WAF policy (OWASP CRS, Prevention mode) — no separate policy cost
  waf_configuration {
    enabled                  = true
    firewall_mode            = "Prevention"
    rule_set_type            = "OWASP"
    rule_set_version         = "3.2"
    request_body_check       = true
    max_request_body_size_kb = 128
    file_upload_limit_mb     = 100
  }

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
      key_vault_secret_id = azurerm_key_vault_certificate.tls.secret_id
    }
  }

  dynamic "probe" {
    for_each = var.manage_routing ? [1] : []
    content {
      name     = "health"
      host     = var.probe_host != "" ? var.probe_host : var.hostname
      path     = "/healthz"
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
      cookie_based_affinity               = "Disabled"
      request_timeout                     = 30
      probe_name                          = "health"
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
