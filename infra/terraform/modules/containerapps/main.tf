# ---------------------------------------------------------------------------
# containerapps module — Azure Container Apps environment (VNet-injected)
# + a reference app (docs/03 Option B). Scale-to-zero on dev, min 1 elsewhere.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "vnet_id" { type = string }
variable "cae_subnet" { type = string } # delegated Microsoft.App/environments
variable "acr_id" { type = string }
variable "key_vault_id" { type = string }
variable "log_analytics_id" { type = string }

variable "environment" {
  description = "dev | uat | prod — controls min replicas."
  type        = string
  default     = "dev"
}

# --- Log Analytics (ACA needs a dedicated workspace reference) ------------

resource "azurerm_log_analytics_workspace" "aca" {
  name                = "log-aca-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = var.tags
}

# --- Container Apps environment (VNet-injected) ---------------------------

resource "azurerm_container_app_environment" "main" {
  name                       = "cae-${var.name_prefix}"
  location                   = var.location
  resource_group_name        = var.rg_name
  log_analytics_workspace_id = azurerm_log_analytics_workspace.aca.id
  # azurerm 4.x: workload_profile_name removed — consumption-only by default
  # (add workload_profile blocks explicitly for dedicated profiles)
  infrastructure_subnet_id       = var.cae_subnet
  internal_load_balancer_enabled = true # private env; ingress via App Gateway
  tags                           = var.tags
}

# --- Managed identity for the reference app -------------------------------

resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${var.name_prefix}-aca-app"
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

# --- Reference app (replace image with your app's digest) ------------------

resource "azurerm_container_app" "app" {
  name                         = "ca-${var.name_prefix}-app"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = var.rg_name
  revision_mode                = "Multiple" # blue/green revisions, instant rollback
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  ingress {
    external_enabled = false # internal; App Gateway fronts it
    target_port      = 8080
    transport        = "auto"

    traffic_weight {
      percentage      = 100
      latest_revision = true
    }
  }

  template {
    # dev scales to zero; uat/prod keep one warm replica
    min_replicas = var.environment == "dev" ? 0 : 1
    max_replicas = 10

    container {
      name   = "app"
      image  = "mcr.microsoft.com/appsvcs/sample/helloworld:latest" # replaced by pipeline digest
      cpu    = 0.5
      memory = "1Gi"

      env {
        name  = "APPINSIGHTS_CONNECTIONSTRING"
        value = "" # set via Key Vault reference in real apps
      }

      readiness_probe {
        transport        = "http" # azurerm 4.x: flat attrs, no http_get block
        port             = 8080
        path             = "/healthz"
        initial_delay    = 5
        interval_seconds = 10
      }

      liveness_probe {
        transport        = "http"
        port             = 8080
        path             = "/healthz"
        initial_delay    = 15
        interval_seconds = 30
      }
    }

    # azurerm 4.x: scale rules are typed blocks in template (no scale/rule nest)
    http_scale_rule {
      name                = "http"
      concurrent_requests = 50
    }
  }
}

# --- Diagnostics ------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "cae" {
  name                       = "diag-${var.name_prefix}-cae"
  target_resource_id         = azurerm_container_app_environment.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "ContainerAppConsoleLogs"
  }
  enabled_log {
    category = "ContainerAppSystemLogs"
  }
  enabled_metric {
    category = "AllMetrics"
  }
}

output "environment_id" {
  value = azurerm_container_app_environment.main.id
}

output "app_fqdn" {
  value = try(azurerm_container_app.app.ingress[0].fqdn, null)
}

output "app_revision" {
  value = azurerm_container_app.app.latest_revision_name
}

output "user_assigned_identity_id" {
  value = azurerm_user_assigned_identity.app.id
}
