# ---------------------------------------------------------------------------
# cluster module — one minimal AKS cluster for the multi-cluster environment.
#
# Deliberately smaller than infra/terraform/modules/aks: no firewall/UDR,
# no Log Analytics/oms_agent, no Key Vault provider, no AGIC, no user pool,
# no SSH key — the two clusters share the subscription's 4-vCPU quota as one
# D2s_v5 system node each, and every kubectl interaction goes through
# `az aks command invoke` (run_command_enabled), which needs no API-server
# network path.
#
# azurerm 4.x naming: role_based_access_control_enabled,
# automatic_upgrade_channel, node_os_upgrade_channel, upgrade_settings.
# ---------------------------------------------------------------------------

resource "azurerm_virtual_network" "main" {
  name                = "vnet-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  address_space       = [var.vnet_cidr]
  tags                = var.tags
}

resource "azurerm_subnet" "nodes" {
  name                 = "snet-${var.name_prefix}-nodes"
  resource_group_name  = var.rg_name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [var.node_subnet_cidr]
}

resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.rg_name
  dns_prefix          = var.name_prefix
  kubernetes_version  = null # let the platform pick the latest supported
  sku_tier            = "Free"
  tags                = var.tags

  # API-server exposure. Dev stays fully private; the run-command feature is
  # on for both clusters because it is the only kubectl access path.
  private_cluster_enabled             = var.private_cluster
  private_dns_zone_id                 = var.private_cluster ? "System" : null
  private_cluster_public_fqdn_enabled = var.private_cluster ? false : null
  run_command_enabled                 = true

  role_based_access_control_enabled = true
  automatic_upgrade_channel         = "patch"     # control-plane + node OS patches
  node_os_upgrade_channel           = "NodeImage" # AKS-managed node image refresh
  image_cleaner_enabled             = false       # keep the pod budget lean
  azure_policy_enabled              = false

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    # No firewall in this environment: nodes egress through their own
    # Standard Load Balancer SNAT.
    outbound_type = "loadBalancer"
    pod_cidr      = var.pod_cidr
    # RFC6598 CGNAT range — outside on-prem 10.0.0.0/8 and 192.168.0.0/16,
    # and identical across the two clusters (service CIDRs never leave their
    # cluster, so dev and prod cannot collide).
    service_cidr   = "100.64.0.0/16"
    dns_service_ip = "100.64.0.10"
  }

  default_node_pool {
    name                 = "system"
    vm_size              = var.vm_size
    vnet_subnet_id       = azurerm_subnet.nodes.id
    node_count           = var.node_count
    auto_scaling_enabled = false
    os_disk_size_gb      = 64
    os_disk_type         = "Managed" # D2s_v5 has temp disk, but Managed keeps it simple
    tags                 = var.tags

    upgrade_settings {
      max_surge                     = "10%"
      drain_timeout_in_minutes      = 0
      node_soak_duration_in_minutes = 0
    }
  }

  identity {
    type = "SystemAssigned"
  }

  lifecycle {
    ignore_changes = [kubernetes_version]
  }
}

# The cluster identity manages its own node-subnet plumbing (same binding the
# landing-zone module makes). TF creates this role assignment, which is why
# the bootstrap stack allow-lists Network Contributor for the pipeline.
resource "azurerm_role_assignment" "cluster_identity_node_subnet" {
  scope                            = azurerm_subnet.nodes.id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.identity[0].principal_id
  skip_service_principal_aad_check = true
}
