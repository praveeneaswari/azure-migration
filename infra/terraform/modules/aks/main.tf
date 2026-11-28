# ---------------------------------------------------------------------------
# aks module — Azure CNI Overlay cluster (docs/03 Option A).
# azurerm 4.x names: role_based_access_control_enabled,
# azure_active_directory_role_based_access_control{tenant_id, admin_group_object_ids,
# azure_rbac_enabled}, automatic_upgrade_channel, node_os_upgrade_channel.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "vnet_id" { type = string }
variable "node_subnet_id" { type = string }
variable "pod_cidr" { type = string } # overlay range from docs/02 §2

variable "node_count" {
  type    = number
  default = 3
}

variable "vm_size" {
  type    = string
  default = "Standard_D4s_v5"
}

variable "acr_id" { type = string }
variable "key_vault_id" { type = string }
variable "log_analytics_id" { type = string }
variable "aad_tenant_id" { type = string }

variable "admin_group_object_ids" {
  description = "Entra ID group IDs allowed cluster-admin (PIM-managed group)."
  type        = list(string)
  default     = []
}

# --- Cluster ---------------------------------------------------------------

resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  dns_prefix          = var.name_prefix
  kubernetes_version  = null # let platform pick latest supported
  tags                = var.tags

  # azurerm 4.x
  role_based_access_control_enabled = true
  oidc_issuer_enabled               = true
  workload_identity_enabled         = true
  image_cleaner_enabled             = true
  image_cleaner_interval_hours      = 168         # weekly stale-image sweep
  automatic_upgrade_channel         = "patch"     # node OS + control plane patches
  node_os_upgrade_channel           = "NodeImage" # AKS-managed node image refresh
  local_account_disabled            = true        # Entra-only auth (az aks get-credentials)

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay" # docs/03 Option A
    pod_cidr            = var.pod_cidr
    network_policy      = "cilium"
    outbound_type       = "userDefinedRouting" # egress via firewall UDR
    service_cidr        = "10.0.0.0/16"        # cluster service CIDR (non-overlapping)
    dns_service_ip      = "10.0.0.10"
  }

  dynamic "azure_active_directory_role_based_access_control" {
    for_each = length(var.admin_group_object_ids) > 0 ? [1] : []
    content {
      tenant_id              = var.aad_tenant_id
      admin_group_object_ids = var.admin_group_object_ids
      azure_rbac_enabled     = true
    }
  }

  # azurerm 4.x: the system pool MUST live in default_node_pool (min 1 block)
  default_node_pool {
    name                 = "system"
    vm_size              = var.vm_size
    vnet_subnet_id       = var.node_subnet_id
    zones                = ["1", "2", "3"]
    node_count           = var.node_count
    auto_scaling_enabled = true # azurerm 4.x rename (was enable_auto_scaling)
    min_count            = 2
    max_count            = 5
    os_disk_size_gb      = 128
    os_disk_type         = "Ephemeral"
    tags                 = var.tags

    node_labels = {
      "node-type" = "system"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  oms_agent {
    log_analytics_workspace_id = var.log_analytics_id
  }

  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }

  monitor_metrics {
    annotations_allowed = true # azurerm 4.x names
    labels_allowed      = true
  }

  lifecycle {
    ignore_changes = [kubernetes_version]
  }
}

# --- System node pool lives in default_node_pool (azurerm 4.x, see above) ---

# --- User pool (template — clone per workload team) ------------------------

resource "azurerm_kubernetes_cluster_node_pool" "user" {
  name                  = "user01"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vm_size               = var.vm_size
  node_count            = var.node_count
  vnet_subnet_id        = var.node_subnet_id
  mode                  = "User"
  zones                 = ["1", "2", "3"]
  auto_scaling_enabled  = true # azurerm 4.x rename (was enable_auto_scaling)
  min_count             = 1
  max_count             = 10
  os_disk_size_gb       = 128
  os_disk_type          = "Ephemeral"
  tags                  = var.tags

  node_labels = {
    "node-type" = "user"
  }

  node_taints = ["workload=standard:NoSchedule"]
}

# --- Identity: ACR pull for kubelet + workload identity for pods ----------

resource "azurerm_role_assignment" "acr_pull" {
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}

resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

# Federated identity: let the "app" KSA pull KV secrets without secrets in Git
resource "azurerm_federated_identity_credential" "app" {
  name                = "fic-${var.name_prefix}-app"
  resource_group_name = var.rg_name
  parent_id           = azurerm_user_assigned_identity.app.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.main.oidc_issuer_url
  subject             = "system:serviceaccount:app:app-sa"
}

resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${var.name_prefix}-aks-app"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags
}

# --- Diagnostics ------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "aks" {
  name                       = "diag-${var.name_prefix}-aks"
  target_resource_id         = azurerm_kubernetes_cluster.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "kube-apiserver"
  }
  enabled_log {
    category = "kube-audit"
  }
  enabled_log {
    category = "kube-audit-admin"
  }
  enabled_log {
    category = "kube-controller-manager"
  }
  enabled_log {
    category = "cluster-autoscaler"
  }
  enabled_metric {
    category = "AllMetrics"
  }
}

output "cluster_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "cluster_id" {
  value = azurerm_kubernetes_cluster.main.id
}

output "oidc_issuer_url" {
  value = azurerm_kubernetes_cluster.main.oidc_issuer_url
}

output "kubelet_identity_principal_id" {
  value = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}

output "user_assigned_identity_id" {
  value = azurerm_user_assigned_identity.app.id
}

output "user_assigned_identity_client_id" {
  value = azurerm_user_assigned_identity.app.client_id
}
