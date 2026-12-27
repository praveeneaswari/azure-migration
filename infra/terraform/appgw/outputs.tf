output "gateway_names" {
  description = "Application Gateway names, keyed by app."
  value       = { for k, m in module.gateway : k => m.name }
}

output "public_ips" {
  description = "Static zone-redundant frontend addresses the DNS labels resolve to."
  value       = { for k, m in module.gateway : k => m.public_ip }
}

output "fqdns" {
  description = "Public hostnames served by each gateway (unchanged from before the WAF layer)."
  value       = { for k, m in module.gateway : k => m.fqdn }
}
