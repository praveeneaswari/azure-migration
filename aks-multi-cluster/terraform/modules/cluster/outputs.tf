output "cluster_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "cluster_id" {
  value = azurerm_kubernetes_cluster.main.id
}

output "vnet_id" {
  value = azurerm_virtual_network.main.id
}

output "subnet_id" {
  value = azurerm_subnet.nodes.id
}

output "private_fqdn" {
  description = "Private API-server FQDN (null when the API server is public)."
  value       = azurerm_kubernetes_cluster.main.private_fqdn
}
