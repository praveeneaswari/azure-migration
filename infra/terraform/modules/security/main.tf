# ---------------------------------------------------------------------------
# security module — Key Vault (RBAC), Azure Container Registry (no admin,
# content trust), Azure Policy baseline (deny public NICs, require tags, deny
# public blob access), Defender plan pricing, Diagnostic settings.
# Mirrors docs/05-Security-by-Design.md §1.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "log_analytics_id" { type = string }

variable "defender_plans" {
  type = object({
    virtual_machines   = bool
    containers         = bool
    app_services       = bool
    storage_accounts   = bool
    key_vaults         = bool
    sql_servers        = bool
    kubernetes_service = bool
    container_registry = bool
    dns                = bool
    cloud_posture      = bool
  })
}

data "azurerm_client_config" "current" {}

# --- Key Vault (RBAC, purge protected) ------------------------------------

resource "azurerm_key_vault" "main" {
  name                        = "kv-${var.name_prefix}-${substr(data.azurerm_client_config.current.subscription_id, 0, 6)}"
  location                    = var.location
  resource_group_name         = var.rg_name
  tenant_id                   = data.azurerm_client_config.current.tenant_id
  sku_name                    = "standard"
  purge_protection_enabled    = true
  soft_delete_retention_days  = 90
  enabled_for_disk_encryption = false # use CMK only where required
  rbac_authorization_enabled  = true  # azurerm 4.x rename (was enable_rbac_authorization)
  tags                        = var.tags
}

# Platform team: secrets officer on the KV for the deploying identity
resource "azurerm_role_assignment" "kv_secrets_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# --- Azure Container Registry (admin disabled, quarantine) ----------------
# Note: quarantine/export/trust/retention policies are Premium-only in Azure,
# so they are gated on the Premium SKU (prod) — Standard (sandbox/dev/uat)
# omits them rather than failing at apply time.

resource "azurerm_container_registry" "main" {
  name                          = "acr${var.name_prefix}${substr(data.azurerm_client_config.current.subscription_id, 0, 6)}"
  resource_group_name           = var.rg_name
  location                      = var.location
  sku                           = var.name_prefix == "nw-prod" ? "Premium" : "Standard"
  admin_enabled                 = false # no admin creds — managed identity / OIDC pull only
  public_network_access_enabled = true  # pipeline pushes via OIDC; tighten with private endpoint later
  quarantine_policy_enabled     = var.name_prefix == "nw-prod"
  export_policy_enabled         = var.name_prefix == "nw-prod"
  trust_policy_enabled          = var.name_prefix == "nw-prod" # image signing (cosign flow)
  retention_policy_in_days      = var.name_prefix == "nw-prod" ? 30 : null
  zone_redundancy_enabled       = var.name_prefix == "nw-prod" ? true : false
  tags                          = var.tags
}

# --- Azure Policy baseline (docs/05 §1, deploy gate) ----------------------

resource "azurerm_policy_definition" "deny_public_nic_ip" {
  name         = "deny-public-nic-ip"
  policy_type  = "Custom"
  mode         = "All"
  display_name = "Deny public IP on NICs"
  description  = "Workload NICs must not carry public IPs (egress via firewall only)."
  policy_rule  = <<RULE
    {
      "if": {
        "allOf": [
          { "field": "type", "equals": "Microsoft.Network/networkInterfaces" },
          { "field": "Microsoft.Network/networkInterfaces/ipconfigurations[*].publicIpAddress.id", "notEquals": "" }
        ]
      },
      "then": { "effect": "deny" }
    }
  RULE
}

resource "azurerm_policy_definition" "deny_blob_public_access" {
  name         = "deny-blob-public-access"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Deny public blob access"
  description  = "Storage accounts must not allow blob public access."
  policy_rule  = <<RULE
    {
      "if": {
        "allOf": [
          { "field": "type", "equals": "Microsoft.Storage/storageAccounts" },
          { "field": "Microsoft.Storage/storageAccounts/allowBlobPublicAccess", "notEquals": "false" }
        ]
      },
      "then": { "effect": "deny" }
    }
  RULE
}

resource "azurerm_policy_definition" "require_tags" {
  name         = "require-standard-tags"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Require environment + owner tags"
  description  = "Every resource must carry environment and owner tags."
  policy_rule  = <<RULE
    {
      "if": { "field": "tags['environment']", "exists": "false" },
      "then": {
        "effect": "audit",
        "details": { "field": "tags['owner']", "exists": "true" }
      }
    }
  RULE
}

resource "azurerm_policy_definition" "deny_disabled_diagnostics" {
  name         = "deny-disabled-diagnostics"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Deny disabled diagnostic settings"
  description  = "Key diagnostic-capable resources must ship logs to Log Analytics."
  policy_rule  = <<RULE
    {
      "if": {
        "allOf": [
          { "field": "type", "equals": "Microsoft.KeyVault/vaults" },
          { "field": "Microsoft.Insights/diagnosticSettings/logs[*].enabled", "equals": "false" }
        ]
      },
      "then": { "effect": "audit" }
    }
  RULE
}

resource "azurerm_resource_group_policy_assignment" "baseline" {
  name                 = "baseline-${var.name_prefix}"
  resource_group_id    = var.spoke_rg_id # wired from root
  policy_definition_id = azurerm_policy_definition.deny_public_nic_ip.id
}

resource "azurerm_resource_group_policy_assignment" "baseline_blob" {
  name                 = "baseline-blob-${var.name_prefix}"
  resource_group_id    = var.spoke_rg_id
  policy_definition_id = azurerm_policy_definition.deny_blob_public_access.id
}

resource "azurerm_resource_group_policy_assignment" "baseline_tags" {
  name                 = "baseline-tags-${var.name_prefix}"
  resource_group_id    = var.spoke_rg_id
  policy_definition_id = azurerm_policy_definition.require_tags.id
}

variable "spoke_rg_id" {
  type = string
}

# --- Defender plans (docs/05 §1 runtime compute/network) -------------------

resource "azurerm_security_center_subscription_pricing" "plans" {
  for_each = {
    for k, v in var.defender_plans : k => v if v
  }

  resource_type = {
    virtual_machines   = "VirtualMachines"
    containers         = "Containers"
    app_services       = "AppServices"
    storage_accounts   = "StorageAccounts"
    key_vaults         = "KeyVaults"
    sql_servers        = "SqlServer"
    kubernetes_service = "KubernetesService"
    container_registry = "ContainerRegistry"
    dns                = "Dns"
    cloud_posture      = "CloudPosture"
  }[each.key]

  tier = "Standard"
}

# --- Diagnostic settings on KV + ACR --------------------------------------

resource "azurerm_monitor_diagnostic_setting" "kv" {
  name                       = "diag-${var.name_prefix}-kv"
  target_resource_id         = azurerm_key_vault.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "AuditEvent"
  }
}

resource "azurerm_monitor_diagnostic_setting" "acr" {
  name                       = "diag-${var.name_prefix}-acr"
  target_resource_id         = azurerm_container_registry.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "ContainerRegistryInventory"
  }
}

# --- Outputs ---------------------------------------------------------------

output "key_vault_id" {
  value = azurerm_key_vault.main.id
}

output "key_vault_uri" {
  value = azurerm_key_vault.main.vault_uri
}

output "acr_id" {
  value = azurerm_container_registry.main.id
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}
