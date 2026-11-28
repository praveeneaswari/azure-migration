# ---------------------------------------------------------------------------
# firewall module — Azure Firewall (Standard/Premium) + Firewall Policy with
# three rule-collection groups (network / application / dnat).
# Mirrors docs/02-LLD-Network-Firewall.md §4.
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "hub_vnet_id" { type = string }
variable "firewall_subnet" { type = string }

variable "sku" {
  description = "Standard | Premium"
  type        = string
  default     = "Standard"
}

variable "log_analytics_id" { type = string }

variable "spoke_address_spaces" {
  type = list(string)
}

variable "hub_address_space" { type = string }

variable "onprem_cidrs" {
  type = list(string)
}

# --- Public IP + Firewall --------------------------------------------------

resource "azurerm_public_ip" "firewall" {
  name                = "pip-${var.name_prefix}-firewall"
  location            = var.location
  resource_group_name = var.rg_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_firewall" "main" {
  name                = "afw-${var.name_prefix}-hub"
  location            = var.location
  resource_group_name = var.rg_name
  sku_name            = "AZFW_VNet" # azurerm 4.x valid value (was "AZFW")
  sku_tier            = var.sku
  ip_configuration {
    name                 = "fw-ipconfig"
    subnet_id            = var.firewall_subnet
    public_ip_address_id = azurerm_public_ip.firewall.id
  }
  tags = var.tags
}

# --- Firewall Policy -------------------------------------------------------

resource "azurerm_firewall_policy" "main" {
  name                = "afwp-${var.name_prefix}-hub"
  location            = var.location
  resource_group_name = var.rg_name
  sku                 = var.sku
  tags                = var.tags

  # TLS inspection left unset (defaults off; enable per-app later — docs/02 §4)

  dynamic "intrusion_detection" {
    for_each = var.sku == "Premium" ? [1] : []
    content {
      mode = "Alert" # alert first, block after tuning (docs/02 §4)
      signature_overrides {
        id    = 0
        state = "OFF"
      }
    }
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "network" {
  name               = "rcg-network"
  firewall_policy_id = azurerm_firewall_policy.main.id
  priority           = 100

  # azurerm 4.x: rules nest inside *_rule_collection blocks
  network_rule_collection {
    name     = "platform-and-hybrid"
    action   = "Allow"
    priority = 100

    # Azure platform DNS/metadata
    rule {
      name                  = "azure-platform-dns"
      source_addresses      = concat(var.spoke_address_spaces, [var.hub_address_space])
      destination_addresses = ["168.63.129.16"]
      destination_ports     = ["53"]
      protocols             = ["Udp"]
    }

    # Hybrid: on-prem
    rule {
      name                  = "to-onprem"
      source_addresses      = var.spoke_address_spaces
      destination_addresses = var.onprem_cidrs
      destination_ports     = ["22", "53", "80", "443", "1433", "3306", "5432"]
      protocols             = ["Tcp", "Udp"]
    }

    # Controlled east-west between Azure VNets
    rule {
      name                  = "azure-vnet-eastwest"
      source_addresses      = var.spoke_address_spaces
      destination_addresses = ["172.16.0.0/12"]
      destination_ports     = ["*"]
      protocols             = ["Tcp", "Udp"]
    }

    # Time + package updates via egress
    rule {
      name                  = "internet-baseline"
      source_addresses      = var.spoke_address_spaces
      destination_addresses = ["Internet"]
      destination_ports     = ["53", "123"]
      protocols             = ["Tcp", "Udp"]
    }
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "application" {
  name               = "rcg-application"
  firewall_policy_id = azurerm_firewall_policy.main.id
  priority           = 200

  application_rule_collection {
    name     = "egress-baseline"
    action   = "Allow"
    priority = 100

    # Azure platform + data plane
    rule {
      name                  = "azure-platform"
      source_addresses      = var.spoke_address_spaces
      destination_fqdn_tags = ["AzureActiveDirectory", "AzureMonitor", "AzureSecurityCenter"]
      destination_fqdns = [
        "*.microsoft.com", "*.windows.net", "*.azure.com", "*.blob.core.windows.net",
        "*.vault.azure.net", "*.data.azure.com", "login.microsoftonline.com",
      ]
      protocols {
        port = "80"
        type = "Http"
      }
      protocols {
        port = "443"
        type = "Https"
      }
    }

    # OS patching
    rule {
      name             = "os-patching"
      source_addresses = var.spoke_address_spaces
      destination_fqdns = [
        "packages.microsoft.com", "deb.debian.org", "archive.ubuntu.com",
        "security.ubuntu.com", "cdn.npmjs.org",
      ]
      protocols {
        port = "443"
        type = "Https"
      }
    }

    # CI source + packages
    rule {
      name             = "ci-source"
      source_addresses = var.spoke_address_spaces
      destination_fqdns = [
        "github.com", "*.githubusercontent.com", "*.githubassets.com", "ghcr.io",
        "api.github.com",
      ]
      protocols {
        port = "443"
        type = "Https"
      }
    }

    # Container registries
    rule {
      name             = "registries"
      source_addresses = var.spoke_address_spaces
      destination_fqdns = [
        "mcr.microsoft.com", "*.data.mcr.microsoft.com", "registry-1.docker.io",
        "docker.io", "*.docker.io", "production.cloudflare.docker.com", "quay.io",
        "*.azurecr.io",
      ]
      protocols {
        port = "443"
        type = "Https"
      }
    }

    # App build ecosystems
    rule {
      name             = "build-ecosystems"
      source_addresses = var.spoke_address_spaces
      destination_fqdns = [
        "pypi.org", "files.pythonhosted.org", "pythonhosted.org",
        "nodejs.org", "registry.npmjs.org", "objects.githubusercontent.com",
      ]
      protocols {
        port = "443"
        type = "Https"
      }
    }
  }
}

# DNAT: intentionally empty (docs/02 §4 — no inbound DNAT; Bastion only).

resource "azurerm_firewall_policy_rule_collection_group" "dnat" {
  name               = "rcg-dnat"
  firewall_policy_id = azurerm_firewall_policy.main.id
  priority           = 300
}

# --- Association + diagnostics --------------------------------------------
# Note: rule-collection groups attach to the policy via firewall_policy_id;
# no separate association resource exists in azurerm 4.x.

resource "azurerm_monitor_diagnostic_setting" "firewall" {
  name                       = "diag-${var.name_prefix}-firewall"
  target_resource_id         = azurerm_firewall.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "AzureFirewallApplicationRule"
  }
  enabled_log {
    category = "AzureFirewallNetworkRule"
  }
  enabled_log {
    category = "AzureFirewallDnsProxy"
  }
  enabled_metric {
    category = "AllMetrics"
  }
}

output "private_ip" {
  value = azurerm_firewall.main.ip_configuration[0].private_ip_address
}

output "firewall_id" {
  value = azurerm_firewall.main.id
}

output "policy_id" {
  value = azurerm_firewall_policy.main.id
}
