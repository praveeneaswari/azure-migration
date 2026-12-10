output "github_client_id" {
  description = "Set as the GitHub repository variable AZURE_CLIENT_ID."
  value       = azuread_application.github.client_id
}

output "github_principal_id" {
  description = "Set as the GitHub repository variable AZURE_PRINCIPAL_ID."
  value       = azuread_service_principal.github.object_id
}

output "tenant_id" {
  description = "Set as the GitHub repository variable AZURE_TENANT_ID."
  value       = var.tenant_id
}

output "subscription_id" {
  description = "Set as the GitHub repository variable AZURE_SUBSCRIPTION_ID."
  value       = var.subscription_id
}

output "state_resource_group_name" {
  description = "Set as the GitHub repository variable TF_STATE_RESOURCE_GROUP."
  value       = azurerm_resource_group.state.name
}

output "state_storage_account_name" {
  description = "Set as the GitHub repository variable TF_STATE_STORAGE_ACCOUNT."
  value       = azurerm_storage_account.state.name
}
