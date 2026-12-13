output "resource_group_names" {
  value = {
    hub        = local.hub_rg_name
    spoke      = local.spoke_rg_name
    security   = local.security_rg_name
    monitoring = local.monitoring_rg_name
  }
}

output "hub_vnet_id" {
  value = module.network.hub_vnet_id
}

output "spoke_vnet_id" {
  value = module.network.spoke_vnet_id
}

output "firewall_private_ip" {
  value = try(module.firewall[0].private_ip, null)
}

output "key_vault_uri" {
  value = module.security.key_vault_uri
}

output "acr_login_server" {
  value = module.security.acr_login_server
}

output "log_analytics_workspace_id" {
  value = module.monitoring.log_analytics_workspace_id
}

output "enabled_compute_options" {
  value = var.compute_options
}

output "aks_cluster_name" {
  value = try(module.aks[0].cluster_name, null)
}

output "aks_app_private_hostname" {
  value = var.deploy_aks_private_app_endpoint ? local.aks_app_hostname : null
}

output "aks_app_private_ip" {
  value = var.deploy_aks_private_app_endpoint ? var.aks_app_routing_private_ip : null
}

output "aks_public_dns_label" {
  value = var.deploy_aks_public_ingress && var.aks_public_dns_label != "" ? var.aks_public_dns_label : null
}

output "aks_app_public_hostname" {
  value = local.aks_public_hostname != "" ? local.aks_public_hostname : null
}

output "aca_environment_id" {
  value = try(module.containerapps[0].environment_id, null)
}

output "appsvc_default_hostname" {
  value = try(module.appservice[0].default_hostname, null)
}

output "vmss_name" {
  value = try(module.vmss[0].vmss_name, null)
}

output "apim_gateway_url" {
  value = try(module.apim[0].gateway_url, null)
}

output "apim_api_url" {
  value = try(module.apim[0].api_url, "")
}

output "apim_portal_url" {
  value = try(module.apim[0].portal_url, null)
}

output "appgw_public_ip" {
  description = "Static IP the public DNS A record points at."
  value       = try(module.appgateway[0].public_ip, null)
}

output "appgw_hostname" {
  value = try(module.appgateway[0].hostname, null)
}

output "public_url" {
  description = "Public HTTPS endpoint, when a public frontend is enabled."
  value = var.environment == "sandbox" && var.compute_options.containerapps ? "https://${module.containerapps[0].app_fqdn}" : (
    local.aks_public_hostname != "" ? "https://${local.aks_public_hostname}" : (
      var.deploy_appgw ? (local.appgw_hostname != "" ? "https://${local.appgw_hostname}" : "https://${module.appgateway[0].public_ip}") : null
    )
  )
}

output "sandbox_expires_at" {
  description = "UTC expiration time used by the independent scheduled cleanup workflow."
  value       = try(time_offset.sandbox_expires_at[0].rfc3339, null)
}

output "dns_zone_name" {
  value = try(module.dns[0].zone_name, null)
}

output "dns_name_servers" {
  description = "Delegate the domain at the registrar to these."
  value       = try(module.dns[0].name_servers, [])
}

# --- SSH ---------------------------------------------------------------------
# One key for every Linux host the stack builds (VM / VMSS / AKS node pools).

output "ssh_admin_username" {
  description = "Linux admin user provisioned at build time on every VM, VMSS and AKS node."
  value       = local.ssh_admin_username
}

output "ssh_public_key" {
  description = "Public key installed at build time on every Linux compute resource."
  value       = local.ssh_public_key
}

output "ssh_private_key" {
  description = "Private half of the auto-generated pair — only set when var.ssh.public_key was left null, and stored in state either way. Export it immediately after apply: terraform output -raw ssh_private_key > key.pem && chmod 600 key.pem"
  value       = try(tls_private_key.ssh[0].private_key_openssh, null)
  sensitive   = true
}
