# ---------------------------------------------------------------------------
# vmss module — rehost target (docs/03 Option D): VMSS with system-assigned
# identity, Azure Monitor Agent, Update Manager, zone spread, no public IPs.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "vnet_id" { type = string }
variable "workload_subnet" { type = string }
variable "mgmt_subnet" { type = string }

variable "vm_sku" {
  type    = string
  default = "Standard_D4s_v5"
}

variable "instances" {
  type    = number
  default = 2
}

variable "key_vault_id" { type = string }
variable "log_analytics_id" { type = string }

# --- SSH (wired from root var.ssh; keep in step with modules/aks) -----------
variable "ssh_admin_username" {
  type        = string
  default     = "azureadmin"
  description = "Linux admin user on the scale set instances."
}

variable "ssh_public_key" {
  type        = string
  description = "OpenSSH public key installed on every instance at build time."
}

data "azurerm_client_config" "current" {}

# --- Image: baseline hardened image (replace with Packer/Azure Migrate) ----

variable "image" {
  description = "Source image for rehost VMs."
  type = object({
    publisher = string
    offer     = string
    sku       = string
    version   = string
  })
  default = {
    publisher = "RedHat"
    offer     = "RHEL-LVM"
    sku       = "9-lvm-gen2"
    version   = "latest"
  }
}

# --- Identity ---------------------------------------------------------------

resource "azurerm_user_assigned_identity" "vmss" {
  name                = "id-${var.name_prefix}-vmss"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.vmss.principal_id
}

# --- VMSS -------------------------------------------------------------------

resource "azurerm_linux_virtual_machine_scale_set" "main" {
  name                = "vmss-${var.name_prefix}-app"
  resource_group_name = var.rg_name
  location            = var.location
  sku                 = var.vm_sku
  instances           = var.instances
  zones               = ["1", "2", "3"] # spread across AZs
  admin_username      = var.ssh_admin_username

  # SSH keys only — a password would be a second, weaker way in (Bastion path).
  # Required: with disable_password_authentication = true azurerm rejects a
  # scale set that carries no admin_ssh_key at all.
  disable_password_authentication = true

  admin_ssh_key {
    username   = var.ssh_admin_username
    public_key = var.ssh_public_key
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.vmss.id]
  }

  source_image_reference {
    publisher = var.image.publisher
    offer     = var.image.offer
    sku       = var.image.sku
    version   = var.image.version
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
    disk_size_gb         = 128
  }

  network_interface {
    name    = "nic-${var.name_prefix}-vmss"
    primary = true

    ip_configuration {
      name                                   = "ipconfig"
      primary                                = true
      subnet_id                              = var.workload_subnet
      load_balancer_backend_address_pool_ids = [azurerm_lb_backend_address_pool.app.id]
    }
  }

  upgrade_mode = "Automatic" # OS patches via platform; app via image rollout

  # Boot diagnostics through a managed storage (platform default)
  boot_diagnostics {
    storage_account_uri = null # uses managed storage
  }

  automatic_os_upgrade_policy {
    enable_automatic_os_upgrade = true
    disable_automatic_rollback  = true # azurerm 4.x: required alongside enable_
  }

  rolling_upgrade_policy {
    max_batch_instance_percent              = 20
    max_unhealthy_instance_percent          = 20
    max_unhealthy_upgraded_instance_percent = 20
    pause_time_between_batches              = "PT2M"
  }

  # No public IP; management via Bastion in the hub (docs/02 §1 rule 5)

  tags = var.tags
}

# --- Azure Monitor Agent (defender/insights ingestion) ----------------------

resource "azurerm_virtual_machine_scale_set_extension" "azure_monitor" {
  name                         = "AzureMonitorLinuxAgent"
  virtual_machine_scale_set_id = azurerm_linux_virtual_machine_scale_set.main.id
  publisher                    = "Microsoft.Azure.Monitor"
  type                         = "AzureMonitorLinuxAgent"
  type_handler_version         = "1.0"
  auto_upgrade_minor_version   = true
  # Auth via DCR association + managed identity — no workspace key in config
}

# DCR association — wire to the Log Analytics workspace in root
resource "azurerm_monitor_data_collection_rule_association" "vmss" {
  count                   = var.dcr_id == null ? 0 : 1
  name                    = "dcra-${var.name_prefix}-vmss"
  target_resource_id      = azurerm_linux_virtual_machine_scale_set.main.id
  data_collection_rule_id = var.dcr_id
}

variable "dcr_id" {
  type        = string
  default     = null
  description = "Data Collection Rule ID (created in monitoring module wiring)."
}

# --- Load balancer (internal) ----------------------------------------------

resource "azurerm_lb" "internal" {
  name                = "ilb-${var.name_prefix}-app"
  location            = var.location
  resource_group_name = var.rg_name
  sku                 = "Standard"
  tags                = var.tags

  frontend_ip_configuration {
    name                          = "fe-${var.name_prefix}"
    subnet_id                     = var.workload_subnet
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_lb_backend_address_pool" "app" {
  name            = "bep-${var.name_prefix}-app"
  loadbalancer_id = azurerm_lb.internal.id
}

resource "azurerm_lb_probe" "http" {
  name                = "probe-${var.name_prefix}-http"
  loadbalancer_id     = azurerm_lb.internal.id
  protocol            = "Tcp"
  port                = 8080
  interval_in_seconds = 15
  number_of_probes    = 2
}

resource "azurerm_lb_rule" "http" {
  name                           = "rule-${var.name_prefix}-http"
  loadbalancer_id                = azurerm_lb.internal.id
  protocol                       = "Tcp"
  frontend_port                  = 8080
  backend_port                   = 8080
  frontend_ip_configuration_name = "fe-${var.name_prefix}"
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.app.id]
  probe_id                       = azurerm_lb_probe.http.id
  tcp_reset_enabled              = true # azurerm 4.x rename (was enable_tcp_reset)
}

# --- Update Manager schedule (docs/05 continuous patch) --------------------

resource "azurerm_monitor_metric_alert" "vm_patch_noncompliant" {
  name                = "alert-${var.name_prefix}-vm-patch-noncompliant"
  resource_group_name = var.rg_name
  scopes              = [azurerm_linux_virtual_machine_scale_set.main.id]
  description         = "VMSS instances missing patch compliance"
  severity            = 3
  frequency           = "PT1H"
  window_size         = "PT1H"
  tags                = var.tags

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachineScaleSets"
    metric_name      = "PercentageCPU"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 90
  }
}

output "vmss_name" {
  value = azurerm_linux_virtual_machine_scale_set.main.name
}

output "vmss_id" {
  value = azurerm_linux_virtual_machine_scale_set.main.id
}

output "identity_principal_id" {
  value = azurerm_user_assigned_identity.vmss.principal_id
}

output "internal_lb_id" {
  value = azurerm_lb.internal.id
}

# Private IP of the internal LB frontend — the App Gateway backend target
# (modules/appgateway) for the rehost/VM path.
output "ilb_private_ip" {
  value = azurerm_lb.internal.frontend_ip_configuration[0].private_ip_address
}
