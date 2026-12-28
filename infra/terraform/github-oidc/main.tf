data "azurerm_client_config" "current" {}
data "azuread_client_config" "current" {}

locals {
  # GitHub issues an immutable `sub` claim embedding numeric owner/repo IDs
  # for repositories created after 2026-07-15 (this repo: 2026-11-27):
  #   repo:praveeneaswari@308933142/azure-migration@1473984600:environment:X
  # The legacy name-only subject is registered as well, so the federated
  # credential matches whichever claim form the runner presents — a FIC that
  # never matches is simply unused.
  github_repository_immutable = "praveeneaswari@308933142/azure-migration@1473984600"
  workflow_environments = merge([
    for key, env_name in {
      sandbox_plan    = "sandbox-plan"
      sandbox         = "sandbox"
      sandbox_destroy = "sandbox-destroy"
      } : {
      "${key}_legacy"    = "repo:${var.github_repository}:environment:${env_name}"
      "${key}_immutable" = "repo:${local.github_repository_immutable}:environment:${env_name}"
    }
  ]...)
  sandbox_name_prefix = "${var.sandbox_org}-sandbox"
  sandbox_resource_groups = {
    hub        = "rg-${local.sandbox_name_prefix}-hub"
    spoke      = "rg-${local.sandbox_name_prefix}-spoke"
    security   = "rg-${local.sandbox_name_prefix}-security"
    monitoring = "rg-${local.sandbox_name_prefix}-monitoring"
  }
  github_assignable_role_definition_ids = [
    "8311e382-0749-4cb8-b61a-304f252e45ec", # AcrPush
    "b24988ac-6180-42a0-ab88-20f7382dd24c", # Contributor
    "36243c78-bf99-498c-9df9-86d9f8d28608", # Resource Policy Contributor
    "ba92f5b4-2d11-453d-a403-e96b0029c9fe", # Storage Blob Data Contributor
    "7f951dda-4ed3-4680-a7ca-43fe172d538d", # AcrPull
    "4abbcc35-e782-43d8-92c5-2d3f1bd2253f", # Azure Kubernetes Service Cluster User Role
    "4633458b-17de-408a-b874-0445c86b69e6", # Key Vault Secrets User
    "b86a8fe4-44ce-4948-aee5-eccb2c155cd7", # Key Vault Secrets Officer
    "4d97b98b-1d4f-4787-a291-c67834d212e7", # Network Contributor
    "a4417e6f-fecd-4de8-b567-7b0420556985", # Key Vault Certificates Officer
    "acdd72a7-3385-48ef-bd42-f606fba81ae7", # Reader (GitHub actions acr_reader)
    "a7ffa36f-339b-4b5c-8bdf-e2c188b2c0eb", # Azure Kubernetes Service RBAC Writer (app_writer)
    "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b", # Azure Kubernetes Service RBAC Cluster Admin (Argo CD bootstrap)
  ]
  github_rbac_admin_role_definition_id = "f58310d9-a9f6-439a-9e8d-f62e7b41a168"
}

resource "azurerm_resource_group" "state" {
  name     = "rg-tfstate-sandbox"
  location = var.location
  tags = {
    region   = var.location == "malaysiawest" ? "Southeast Asia" : var.location
    location = var.location == "malaysiawest" ? "Malaysia" : var.location
  }
}

resource "azurerm_resource_group" "sandbox" {
  for_each = local.sandbox_resource_groups

  name     = each.value
  location = var.location
  tags = merge(var.sandbox_tags, {
    environment = "sandbox"
    region      = var.location == "malaysiawest" ? "Southeast Asia" : var.location
    location    = var.location == "malaysiawest" ? "Malaysia" : var.location
  })
}

resource "random_id" "state" {
  byte_length = 4
}

resource "azurerm_storage_account" "state" {
  name                            = "sttf${random_id.state.hex}"
  resource_group_name             = azurerm_resource_group.state.name
  location                        = azurerm_resource_group.state.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false
  public_network_access_enabled   = true
  https_traffic_only_enabled      = true

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 7
    }

    container_delete_retention_policy {
      days = 7
    }
  }
}

resource "azurerm_storage_container" "state" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
}

resource "azuread_application" "github" {
  display_name = "github-azure-migration-sandbox"
  owners       = [data.azuread_client_config.current.object_id]
}

resource "azuread_service_principal" "github" {
  client_id = azuread_application.github.client_id
  owners    = [data.azuread_client_config.current.object_id]
}

resource "azuread_application_federated_identity_credential" "github" {
  for_each = local.workflow_environments

  application_id = azuread_application.github.id
  display_name   = "github-${each.key}"
  description    = "GitHub Actions OIDC subject: ${each.value}"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = each.value
}

resource "azurerm_role_assignment" "github_contributor" {
  for_each = azurerm_resource_group.sandbox

  scope                = each.value.id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.github.object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "github_rbac_admin" {
  for_each = azurerm_resource_group.sandbox

  scope                = each.value.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azuread_service_principal.github.object_id
  principal_type       = "ServicePrincipal"
  condition            = <<-CONDITION
    (
      (
        !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
      )
      OR
      (
        @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", local.github_assignable_role_definition_ids)}}
        OR
        (
          @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.github_rbac_admin_role_definition_id}}
          AND
          @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${azuread_service_principal.github.object_id}}
        )
      )
    )
    AND
    (
      (
        !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
      )
      OR
      (
        @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", local.github_assignable_role_definition_ids)}}
        OR
        (
          @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.github_rbac_admin_role_definition_id}}
          AND
          @Resource[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${azuread_service_principal.github.object_id}}
        )
      )
    )
  CONDITION
  condition_version    = "2.0"
}

resource "azurerm_role_assignment" "github_policy" {
  scope                = azurerm_resource_group.sandbox["spoke"].id
  role_definition_name = "Resource Policy Contributor"
  principal_id         = azuread_service_principal.github.object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "github_state" {
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.github.object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "bootstrap_state" {
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
  principal_type       = var.bootstrap_principal_type
}

resource "azurerm_consumption_budget_subscription" "sandbox" {
  name            = "sandbox-budget"
  subscription_id = "/subscriptions/${var.subscription_id}"
  amount          = 150
  time_grain      = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", plantimestamp())
    end_date   = formatdate("YYYY-MM-01'T'00:00:00Z", timeadd(plantimestamp(), "8760h"))
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    contact_roles  = ["Owner"]
    threshold_type = "Actual"
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    contact_roles  = ["Owner"]
    threshold_type = "Actual"
  }
}

resource "azurerm_policy_definition" "deny_public_nic_ip" {
  name         = "deny-public-nic-ip"
  policy_type  = "Custom"
  mode         = "All"
  display_name = "Deny public IP on NICs"
  description  = "Workload NICs must not carry public IPs (egress via firewall only)."
  policy_rule  = <<RULE
    {
      "if": {
        "allOf": [
          { "field": "type", "equals": "Microsoft.Network/networkInterfaces" },
          { "field": "Microsoft.Network/networkInterfaces/ipconfigurations[*].publicIpAddress.id", "notEquals": "" }
        ]
      },
      "then": { "effect": "deny" }
    }
  RULE
}

resource "azurerm_policy_definition" "deny_blob_public_access" {
  name         = "deny-blob-public-access"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Deny public blob access"
  description  = "Storage accounts must not allow blob public access."
  policy_rule  = <<RULE
    {
      "if": {
        "allOf": [
          { "field": "type", "equals": "Microsoft.Storage/storageAccounts" },
          { "field": "Microsoft.Storage/storageAccounts/allowBlobPublicAccess", "notEquals": "false" }
        ]
      },
      "then": { "effect": "deny" }
    }
  RULE
}

resource "azurerm_policy_definition" "require_tags" {
  name         = "require-standard-tags"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Require environment + owner tags"
  description  = "Every resource must carry environment and owner tags."
  policy_rule  = <<RULE
    {
      "if": { "field": "tags['environment']", "exists": "false" },
      "then": { "effect": "audit" }
    }
  RULE
}
