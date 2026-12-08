# ---------------------------------------------------------------------------
# dns module — public DNS zone + records (docs/02 §6).
# The customer's recursive resolver ends up here: A record → App Gateway
# static IP. Nothing else in the landing zone needs a public record (VMs,
# AKS nodes and PaaS have no public IPs — docs/02 §1).
# ---------------------------------------------------------------------------

variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "zone_name" {
  type        = string
  description = "Public zone apex, e.g. example.com — set per environment (docs/02 §6)."
}

variable "records" {
  type = list(object({
    name    = string # '' = apex, 'www' = www.example.com
    ttl     = number
    records = list(string)
  }))
  default     = []
  description = "A/AAAA records. target_resource_id is intentionally not used — plain IPs keep the zone independent of the gateway module."
}

resource "azurerm_dns_zone" "public" {
  name                = var.zone_name
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_dns_a_record" "records" {
  for_each = { for r in var.records : "${r.name}|${var.zone_name}" => r }

  name                = each.value.name
  zone_name           = azurerm_dns_zone.public.name
  resource_group_name = var.rg_name
  ttl                 = each.value.ttl
  records             = each.value.records
  tags                = var.tags
}

output "zone_id" {
  value = azurerm_dns_zone.public.id
}

output "zone_name" {
  value = azurerm_dns_zone.public.name
}

output "name_servers" {
  value = azurerm_dns_zone.public.name_servers
}
