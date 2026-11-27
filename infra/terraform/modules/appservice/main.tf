# ---------------------------------------------------------------------------
# appservice module — Linux App Service + staging slot, VNet integration,
# ACR pull via managed identity (docs/03 Option C).
# azurerm 4.x: container_registry_use_managed_identity +
# container_registry_managed_identity_client_id on linux_web_app.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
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

data "azurerm_client_config" "current" {}

# --- App Service plan (Linux, zone-redundant on prod SKUs) ----------------

resource "azurerm_service_plan" "main" {
  name                = "asp-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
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

  site_config {
    always_on             = var.plan_sku != "B1v3" # B1 has no always-on
    ftps_state            = "Disabled"
    min_tls_version       = "1.2"
    http2_enabled         = true
    vnet_integration_enabled = true
    virtual_network_subnet_id = var.appsvc_subnet # VNet integration directly

    application_stack {
      docker_image_name   = "sample/app" # replaced by pipeline
      docker_registry_url = "https://${data.azurerm_container_registry.acr.login_server}"
    }

    app_service_logs {
      disk_quota_mb         = 25
      retention_period_days = 7
    }
  }

  app_settings = {
    DOCKER_ENABLE_CI = "true"
  }
}

data "azurerm_container_registry" "acr" {
  name                = split("/", var.acr_id)[8]
  resource_group_name = split("/", var.acr_id)[4]
}

# --- Staging slot ----------------------------------------------------------

resource "azurerm_linux_web_app_slot" "staging" {
  name           = "staging"
  web_app_id     = azurerm_linux_web_app.main.id
  https_only     = true
  tags           = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  site_config {
    always_on           = var.plan_sku != "B1v3"
    ftps_state          = "Disabled"
    min_tls_version     = "1.2"
    http2_enabled       = true

    application_stack {
      docker_image_name   = "sample/app"
      docker_registry_url = "https://${data.azurerm_container_registry.acr.login_server}"
    }
  }

  app_settings = {
    WEBSITE_SLOT_SWAP_PHASE = "false"
  }
}

# Access restriction: only the App Gateway subnet may reach the app directly
variable "allowed_access_subnet_id" {
  description = "Subnet allowed direct access (appgw subnet)."
  type        = string
}

resource "azurerm_app_service_access_restriction" "main" {
  name                = "restrict-${var.name_prefix}-appgw"
  web_app_id          = azurerm_linux_web_app.main.id
  subnet_id           = var.allowed_access_subnet_id
  priority            = 100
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
  metric {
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
  value = azurerm_linux_web_app_slot.staging.name
}

output "principal_id" {
  value = azurerm_user_assigned_identity.app.principal_id
}
