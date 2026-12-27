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

# Drives outbound_type: userDefinedRouting is only valid when a firewall
# supplies the subnet's default route.
variable "deploy_firewall" {
  type    = bool
  default = false
}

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
variable "admin_principal_object_id" { type = string }
variable "sandbox" {
  type    = bool
  default = false
}

variable "admin_group_object_ids" {
  description = "Entra ID group IDs allowed cluster-admin (PIM-managed group)."
  type        = list(string)
  default     = []
}

# --- SSH (wired from root var.ssh; keep in step with modules/vmss) ----------
# Node SSH is a separate control from cluster auth: local_account_disabled
# gates kubectl/API access, linux_profile gates the node VMs' authorized_keys.

variable "ssh_admin_username" {
  type        = string
  default     = "azureadmin"
  description = "Linux admin user on the cluster nodes."
}

variable "ssh_public_key" {
  type        = string
  description = "OpenSSH public key installed on every node at build time."
}

# --- AGIC (docs/03 §2) — ingress via the platform App Gateway --------------
# Off by default: AGIC takes over the gateway's listeners/rules (see
# modules/appgateway manage_routing), so exactly one routing owner per
# gateway. Enable deploy_agic at the root once the app ships its Ingress.

variable "deploy_agic" {
  type        = bool
  default     = false
  description = "Enable the applicationgw ingress addon bound to an existing gateway."
}

variable "appgw_id" {
  type        = string
  default     = null
  description = "Existing Application Gateway ID (required when deploy_agic=true)."
}

variable "appgw_subnet_id" {
  type        = string
  default     = null
  description = "App Gateway subnet — AGIC identity needs Network Contributor on it."
}

# --- Cluster ---------------------------------------------------------------

resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  dns_prefix          = var.name_prefix
  kubernetes_version  = null # let platform pick latest supported
  sku_tier            = var.sandbox ? "Free" : null
  # Keep the sandbox API private; manage it with Azure-authenticated run command.
  private_cluster_enabled             = var.sandbox
  private_dns_zone_id                 = var.sandbox ? "System" : null
  private_cluster_public_fqdn_enabled = var.sandbox ? false : null
  run_command_enabled                 = var.sandbox
  azure_policy_enabled                = var.sandbox
  tags                                = var.tags

  # azurerm 4.x
  role_based_access_control_enabled = true
  oidc_issuer_enabled               = true
  workload_identity_enabled         = true
  image_cleaner_enabled             = true
  image_cleaner_interval_hours      = 168         # weekly stale-image sweep
  automatic_upgrade_channel         = "patch"     # node OS + control plane patches
  node_os_upgrade_channel           = "NodeImage" # AKS-managed node image refresh
  local_account_disabled            = true        # Entra-only auth (az aks get-credentials)

  # Node SSH key. Without this block AKS mints its own pair and discards the
  # private half, so the node VMs end up with an authorized_keys entry nobody
  # holds — which is exactly how an unreachable scale set happens. This is
  # deliberately set here rather than left to the platform default.
  linux_profile {
    admin_username = var.ssh_admin_username

    ssh_key {
      key_data = var.ssh_public_key
    }
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay" # docs/03 Option A
    network_data_plane  = "cilium"
    pod_cidr            = var.pod_cidr
    network_policy      = "cilium"
    # userDefinedRouting needs a firewall-supplied default route; dev/uat/sandbox
    # run deploy_firewall=false, leaving nodes with a UDR and no default route,
    # no NAT gateway and no public IPs (no egress at all).
    outbound_type = var.deploy_firewall ? "userDefinedRouting" : "loadBalancer"
    # MUST NOT overlap onpremCidrs (10.0.0.0/8, 192.168.0.0/16) — the previous
    # 10.0.0.0/16 sat inside the on-prem /8. RFC6598 CGNAT range instead.
    service_cidr = "100.64.0.0/16" # cluster service CIDR (non-overlapping)
    # must be a member of service_cidr — 10.0.0.10 is not inside 100.64.0.0/16
    dns_service_ip = "100.64.0.10"
  }

  # Always declared: local_account_disabled = true means that with no AAD
  # profile nobody can authenticate to the cluster at all.
  azure_active_directory_role_based_access_control {
    tenant_id              = var.aad_tenant_id
    admin_group_object_ids = var.admin_group_object_ids
    azure_rbac_enabled     = true
  }

  # azurerm 4.x: the system pool MUST live in default_node_pool (min 1 block)
  default_node_pool {
    name           = "system"
    vm_size        = var.vm_size
    vnet_subnet_id = var.node_subnet_id
    # Sandbox: aks_node_count=1 → one system node, leaving two of the
    # four-vCPU regional quota for the user pool below.
    zones                   = var.sandbox ? ["1", "3"] : ["1", "2", "3"]
    node_count              = var.node_count
    auto_scaling_enabled    = !var.sandbox
    min_count               = var.sandbox ? null : 2
    max_count               = var.sandbox ? null : 5
    max_pods                = var.sandbox ? 50 : null
    host_encryption_enabled = var.sandbox
    os_disk_size_gb         = var.sandbox ? 64 : 128
    os_disk_type            = var.sandbox ? "Managed" : "Ephemeral"
    tags                    = var.tags

    upgrade_settings {
      max_surge                     = "10%"
      drain_timeout_in_minutes      = 0
      node_soak_duration_in_minutes = 0
    }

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

  # AGIC bound to the landing zone's App Gateway (docs/03 §2). The addon's
  # identity is created with the cluster, so its RBAC is granted below.
  dynamic "ingress_application_gateway" {
    for_each = var.deploy_agic && var.appgw_id != null ? [1] : []
    content {
      gateway_id = var.appgw_id
    }
  }

  monitor_metrics {
    annotations_allowed = true # azurerm 4.x names
    labels_allowed      = true
  }

  lifecycle {
    ignore_changes = [kubernetes_version]
  }
}

resource "azurerm_role_assignment" "cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = var.admin_principal_object_id
}

# --- System node pool lives in default_node_pool (azurerm 4.x, see above) ---

# --- User pool (sandbox runs system + user pools; clone per workload team) --

resource "azurerm_kubernetes_cluster_node_pool" "user" {
  count                 = 1
  name                  = "user01"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vm_size               = var.vm_size
  node_count            = var.node_count
  vnet_subnet_id        = var.node_subnet_id
  mode                  = "User"
  zones                 = var.sandbox ? ["1", "3"] : ["1", "2", "3"]
  auto_scaling_enabled  = !var.sandbox # azurerm 4.x rename (was enable_auto_scaling)
  min_count             = var.sandbox ? null : 1
  max_count             = var.sandbox ? null : 10
  # D2s_v5 sandbox nodes take Managed OS disks; the larger non-sandbox VMs
  # have enough temp storage for Ephemeral.
  os_disk_size_gb = var.sandbox ? 64 : 128
  os_disk_type    = var.sandbox ? "Managed" : "Ephemeral"
  tags            = var.tags

  # Match the AKS defaults so refresh doesn't produce perpetual drift
  # (same block as the system pool above).
  upgrade_settings {
    max_surge                     = "10%"
    drain_timeout_in_minutes      = 0
    node_soak_duration_in_minutes = 0
  }

  node_labels = {
    "node-type" = "user"
  }

  # The sandbox's system pods need ~2.6 CPU while a single system node has
  # ~1.9, so system components must be schedulable on the user pool too —
  # no isolation taint there. Larger environments keep the workload taint;
  # the sample app still pins itself to this pool via node-type=user.
  node_taints = var.sandbox ? [] : ["workload=standard:NoSchedule"]
}

# --- Identity: ACR pull for kubelet + workload identity for pods ----------

resource "azurerm_role_assignment" "acr_pull" {
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}

resource "azurerm_role_assignment" "node_subnet_network_contributor" {
  scope                            = var.node_subnet_id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.identity[0].principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

# --- AGIC RBAC (docs/03 §2) -------------------------------------------------
# The addon identity is minted with the cluster and starts reconciling
# immediately; skip_service_principal_aad_check avoids the AAD replication
# race on first apply. AGIC needs Contributor on the gateway (to write
# listeners/rules) and Network Contributor on its subnet (backend pools).

resource "azurerm_role_assignment" "agic_appgw_contributor" {
  # Nested conditional rather than `&&`: on a fresh apply the gateway id is
  # unknown until apply, and `false && unknown` evaluates to unknown, which
  # makes count undeterminable at plan time. The outer condition is a known
  # bool, so Terraform picks a branch without touching the unknown operand.
  count = var.deploy_agic ? (var.appgw_id != null ? 1 : 0) : 0

  scope                            = var.appgw_id
  role_definition_name             = "Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "agic_subnet_network_contributor" {
  # same plan-time count rule as agic_appgw_contributor above
  count = var.deploy_agic ? (var.appgw_subnet_id != null ? 1 : 0) : 0

  scope                            = var.appgw_subnet_id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
  skip_service_principal_aad_check = true
}

# Federated identity: let the "app" KSA pull KV secrets without secrets in Git
resource "azurerm_federated_identity_credential" "app" {
  name                      = "fic-${var.name_prefix}-app"
  user_assigned_identity_id = azurerm_user_assigned_identity.app.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = azurerm_kubernetes_cluster.main.oidc_issuer_url
  subject                   = "system:serviceaccount:app:app-sa"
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
