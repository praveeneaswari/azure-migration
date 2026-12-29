output "cluster_name" {
  value = module.cluster.cluster_name
}

output "resource_group_name" {
  value = var.resource_group_name
}

output "private_fqdn" {
  value = module.cluster.private_fqdn
}

output "subnet_id" {
  value = module.cluster.subnet_id
}
