# ---------------------------------------------------------------------------
# appservice module — Linux App Service + staging slot, VNet integration,
# ACR pull via managed identity (docs/03 Option C).
# azurerm 4.x: container_registry_use_managed_identity +
# container_registry_managed_identity_client_id on linux_web_app.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "plan_rg_name" {
  type        = string
  description = "Resource group for the App Service plan. Empty uses rg_name."
  default     = ""
}
variable "tags" { type = map(string) }

variable "vnet_id" { type = string }
variable "appsvc_subnet" { type = string } # delegated Microsoft.Web/serverFarms
variable "plan_sku" {
  type    = string
  default = "P1v3"
}
variable "acr_id" { type = string }
variable "key_vault_id" { type = string }
variable "log_analytics_id" { type = string }

variable "apim_public_ips" {
  type        = list(string)
  default     = []
  description = "APIM egress IPs to allow alongside the App Gateway subnet (docs/10 §4). Empty for Consumption tier (shared egress)."
}
variable "allow_apim_service_tag" {
  type    = bool
  default = false
}
variable "deploy_staging_slot" {
  type    = bool
  default = true
}
variable "container_image" {
  type    = string
  default = ""
}

data "azurerm_client_config" "current" {}

# --- App Service plan (Linux, zone-redundant on prod SKUs) ----------------

resource "azurerm_service_plan" "main" {
  name                = "asp-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.plan_rg_name != "" ? var.plan_rg_name : var.rg_name
  os_type             = "Linux"
  sku_name            = var.plan_sku
  tags                = var.tags

  zone_balancing_enabled = contains(["P1v3", "P2v3", "P3v3", "P1v2", "P2v2"], var.plan_sku)
}

# --- Identity ---------------------------------------------------------------

resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${var.name_prefix}-webapp"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_role_assignment" "acr_pull" {
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

# --- Web app (production slot) ---------------------------------------------

resource "azurerm_linux_web_app" "main" {
  name                = "app-${var.name_prefix}-web"
  location            = var.location
  resource_group_name = var.rg_name
  service_plan_id     = azurerm_service_plan.main.id
  https_only          = true
  tags                = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  # azurerm 4.x: VNet integration is a top-level attribute (no site_config
  # virtual_network_subnet_id / vnet_integration_enabled any more)
  virtual_network_subnet_id = var.appsvc_subnet # delegated Microsoft.Web/serverFarms

  site_config {
    always_on           = true
    ftps_state          = "Disabled"
    minimum_tls_version = "1.2"
    http2_enabled       = true

    # ACR pull via the user-assigned identity (docs/03 Option C)
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.app.client_id

    # Access restriction: only the App Gateway subnet reaches the app directly
    # (azurerm 4.x: inline ip_restriction replaces azurerm_app_service_access_restriction)
    ip_restriction_default_action = "Deny"

    ip_restriction {
      name                      = "allow-appgw"
      priority                  = 100
      action                    = "Allow"
      virtual_network_subnet_id = var.allowed_access_subnet_id
    }

    dynamic "ip_restriction" {
      for_each = var.allow_apim_service_tag ? [1] : []
      content {
        name        = "allow-apim-service-tag"
        priority    = 105
        action      = "Allow"
        service_tag = "ApiManagement"
      }
    }

    # APIM -> this app: exact egress IPs (Developer/Basic/Standard/Premium
    # publish exclusive statics). One rule per IP, priorities 110+ (docs/10).
    # Also on the staging slot so a swap can't lose the gateway's access.
    dynamic "ip_restriction" {
      for_each = var.apim_public_ips
      content {
        name        = "allow-apim-${ip_restriction.key}"
        priority    = 110 + ip_restriction.key
        action      = "Allow"
        ip_address  = ip_restriction.value
        description = "API Management egress (docs/10)"
      }
    }

    application_stack {
      docker_image_name   = var.container_image != "" ? var.container_image : "sample-app:latest"
      docker_registry_url = "https://${data.azurerm_container_registry.acr.login_server}"
    }
  }

  # azurerm 4.x: http logs live in the top-level logs block
  logs {
    http_logs {
      file_system {
        retention_in_days = 7
        retention_in_mb   = 25
      }
    }
  }

  app_settings = {
    DOCKER_ENABLE_CI = "true"
    WEBSITES_PORT    = "8080"
  }

  depends_on = [azurerm_role_assignment.acr_pull]
}

data "azurerm_container_registry" "acr" {
  name                = split("/", var.acr_id)[8]
  resource_group_name = split("/", var.acr_id)[4]
}

# --- Staging slot ----------------------------------------------------------

resource "azurerm_linux_web_app_slot" "staging" {
  count          = var.deploy_staging_slot ? 1 : 0
  name           = "staging"
  app_service_id = azurerm_linux_web_app.main.id # azurerm 4.x rename (was web_app_id)
  https_only     = true
  tags           = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  site_config {
    always_on           = true
    ftps_state          = "Disabled"
    minimum_tls_version = "1.2"
    http2_enabled       = true

    ip_restriction_default_action = "Deny"

    ip_restriction {
      name                      = "allow-appgw"
      priority                  = 100
      action                    = "Allow"
      virtual_network_subnet_id = var.allowed_access_subnet_id
    }

    dynamic "ip_restriction" {
      for_each = var.allow_apim_service_tag ? [1] : []
      content {
        name        = "allow-apim-service-tag"
        priority    = 105
        action      = "Allow"
        service_tag = "ApiManagement"
      }
    }

    # keep slot config identical to prod (swap swaps restrictions too)
    dynamic "ip_restriction" {
      for_each = var.apim_public_ips
      content {
        name        = "allow-apim-${ip_restriction.key}"
        priority    = 110 + ip_restriction.key
        action      = "Allow"
        ip_address  = ip_restriction.value
        description = "API Management egress (docs/10)"
      }
    }

    application_stack {
      docker_image_name   = var.container_image != "" ? var.container_image : "sample-app:latest"
      docker_registry_url = "https://${data.azurerm_container_registry.acr.login_server}"
    }
  }

  app_settings = {
    WEBSITE_SLOT_SWAP_PHASE = "false"
  }
}

# Access restriction: only the App Gateway subnet may reach the app directly
# (declared inline in site_config above — azurerm 4.x has no
# azurerm_app_service_access_restriction resource)
variable "allowed_access_subnet_id" {
  description = "Subnet allowed direct access (appgw subnet)."
  type        = string
}

# --- Diagnostics ------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "web" {
  name                       = "diag-${var.name_prefix}-web"
  target_resource_id         = azurerm_linux_web_app.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "AppServiceHTTPLogs"
  }
  enabled_log {
    category = "AppServiceConsoleLogs"
  }
  enabled_log {
    category = "AppServiceAuditLogs"
  }
  enabled_metric {
    category = "AllMetrics"
  }
}

output "app_service_name" {
  value = azurerm_linux_web_app.main.name
}

output "default_hostname" {
  value = azurerm_linux_web_app.main.default_hostname
}

output "staging_slot_name" {
  value = try(azurerm_linux_web_app_slot.staging[0].name, null)
}

output "principal_id" {
  value = azurerm_user_assigned_identity.app.principal_id
}
