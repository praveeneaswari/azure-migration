# ---------------------------------------------------------------------------
# monitoring module — Log Analytics, App Insights, Azure Monitor alerts,
# NSG flow logs, dashboards. Feeds every other module's diagnostics.
# Mirrors docs/01 §7 and docs/05 §1 (Sentinel placeholder).
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

# --- Log Analytics + App Insights -----------------------------------------

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  sku                 = "PerGB2018"
  retention_in_days   = 90
  daily_quota_gb      = 1
  tags                = var.tags
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  tags                = var.tags
}

# --- Action group: platform team ------------------------------------------

resource "azurerm_monitor_action_group" "platform" {
  name                = "ag-${var.name_prefix}-platform"
  resource_group_name = var.rg_name
  short_name          = "plat"

  email_receiver {
    name          = "platform-oncall"
    email_address = "platform-oncall@example.com" # fill in
  }

}

# --- Default alerts (docs/01 §11 metrics) ---------------------------------
# Scopes are injected by root (firewall ID, gateway ID, subscription ID).

variable "alert_scopes" {
  description = "Resource IDs to monitor (firewall, VPN gateway, subscription for activity log)."
  type        = list(string)
  default     = []
}

variable "subscription_id" {
  type    = string
  default = ""
}

variable "firewall_alert_enabled" {
  type    = bool
  default = true
}

variable "vpn_alert_enabled" {
  type    = bool
  default = true
}

resource "azurerm_monitor_metric_alert" "firewall_health" {
  count                    = var.firewall_alert_enabled ? 1 : 0
  name                     = "alert-${var.name_prefix}-firewall-health"
  resource_group_name      = var.rg_name
  scopes                   = var.alert_scopes
  target_resource_type     = "Microsoft.Network/azureFirewalls"
  target_resource_location = var.location
  description              = "Azure Firewall health probe failure"
  severity                 = 1
  frequency                = "PT1M"
  window_size              = "PT5M"
  tags                     = var.tags

  criteria {
    metric_namespace = "Microsoft.Network/azureFirewalls"
    metric_name      = "FirewallHealth"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.platform.id
  }
}

resource "azurerm_monitor_metric_alert" "vpn_tunnel_down" {
  count                    = var.vpn_alert_enabled ? 1 : 0
  name                     = "alert-${var.name_prefix}-vpn-tunnel-down"
  resource_group_name      = var.rg_name
  scopes                   = var.alert_scopes
  target_resource_type     = "Microsoft.Network/virtualNetworkGateways"
  target_resource_location = var.location
  description              = "S2S VPN tunnel down > 5 min"
  severity                 = 2
  frequency                = "PT1M"
  window_size              = "PT5M"
  tags                     = var.tags

  criteria {
    metric_namespace = "Microsoft.Network/virtualNetworkGateways"
    metric_name      = "TunnelEgress"
    aggregation      = "Total"
    operator         = "Equals"
    threshold        = 0
  }

  action {
    action_group_id = azurerm_monitor_action_group.platform.id
  }
}

resource "azurerm_monitor_activity_log_alert" "nsg_rule_denied" {
  name                = "alert-${var.name_prefix}-nsg-deny-spike"
  location            = "global" # azurerm 4.x: required (activity log alerts are global)
  resource_group_name = var.rg_name
  description         = "Suspicious deny activity on NSGs"
  scopes              = ["/subscriptions/${var.subscription_id}"]
  tags                = var.tags

  criteria {
    category = "Security"
    level    = "Informational"
  }

  action {
    action_group_id = azurerm_monitor_action_group.platform.id
  }
}

# --- NSG flow logs (retention -> Sentinel ingestion later) -----------------

resource "azurerm_network_watcher" "main" {
  name                = "nw-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_network_watcher_flow_log" "spoke" {
  count                = var.spoke_nsg_id != null && var.flow_log_storage_id != null ? 1 : 0
  name                 = "nsgflow-${var.name_prefix}-spoke"
  network_watcher_name = azurerm_network_watcher.main.name
  resource_group_name  = var.rg_name
  target_resource_id   = var.spoke_nsg_id # wired from root
  storage_account_id   = var.flow_log_storage_id
  enabled              = true
  tags                 = var.tags

  # azurerm 4.x: retention is a block now (retention attr removed)
  retention_policy {
    enabled = true
    days    = 30
  }

  traffic_analytics {
    enabled               = true
    workspace_id          = azurerm_log_analytics_workspace.main.workspace_id
    workspace_region      = azurerm_log_analytics_workspace.main.location
    workspace_resource_id = azurerm_log_analytics_workspace.main.id
    interval_in_minutes   = 10
  }
}

variable "spoke_nsg_id" {
  type    = string
  default = null
}

variable "flow_log_storage_id" {
  type    = string
  default = null
}

# --- Sentinel (placeholder — enable via Azure Portal/CLI first) -----------
# azurerm_sentinel_* resources require the Sentinel solution provisioned;
# wire analytics rules + playbooks after the workspace is onboarded.

# --- Outputs ---------------------------------------------------------------

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.main.id
}

output "log_analytics_workspace_name" {
  value = azurerm_log_analytics_workspace.main.name
}

output "app_insights_id" {
  value = azurerm_application_insights.main.id
}

output "app_insights_instrumentation_key" {
  value     = azurerm_application_insights.main.instrumentation_key
  sensitive = true
}

output "app_insights_connection_string" {
  value     = azurerm_application_insights.main.connection_string
  sensitive = true
}

output "action_group_id" {
  value = azurerm_monitor_action_group.platform.id
}
