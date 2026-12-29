# ---------------------------------------------------------------------------
# Bootstrap — state backend, workload resource groups and the least-privilege
# grants the GitHub Actions service principal needs to run the dev/prod
# pipelines. Mirrors infra/terraform/github-oidc (whose state was lost in the
# 2026-12-29 wipe): same fixed state-account name, same conditional RBAC
# allow-list, but it only owns what does not exist yet — the surviving app
# registration and its federated credentials are left unmanaged on purpose.
# ---------------------------------------------------------------------------

locals {
  # Roles the pipeline is allowed to assign (copy of the original allow-list:
  # TF creates a Network Contributor binding for the cluster identity, and
  # Argo CD bootstrap historically needed the AKS RBAC roles).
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
    "acdd72a7-3385-48ef-bd42-f606fba81ae7", # Reader
    "a7ffa36f-339b-4b5c-8bdf-e2c188b2c0eb", # Azure Kubernetes Service RBAC Writer
    "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b", # Azure Kubernetes Service RBAC Cluster Admin
  ]
  github_rbac_admin_role_definition_id = "f58310d9-a9f6-439a-9e8d-f62e7b41a168" # Role Based Access Control Administrator

  common_tags = {
    workload           = "multi-cluster"
    owner              = "praveen"
    dataclassification = "internal"
    managedby          = "terraform"
  }
}

# --- State backend (matches GitHub variables TF_STATE_*) --------------------

resource "azurerm_resource_group" "state" {
  name     = var.state_resource_group_name
  location = var.location
  tags = merge(local.common_tags, {
    environment = "shared"
  })
}

resource "azurerm_storage_account" "state" {
  name                            = var.state_storage_account_name
  resource_group_name             = azurerm_resource_group.state.name
  location                        = azurerm_resource_group.state.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  # Keys stay ENABLED: the provider's own post-create data-plane readiness
  # check (and container management from a workstation) authenticates with the
  # account key, and a keyless account fails that wait with 403
  # KeyBasedAuthenticationNotPermitted. CI never sees a key — the pipeline
  # reaches the data plane with Azure AD (use_azuread_auth=true) through the
  # Storage Blob Data Contributor grants below.
  shared_access_key_enabled     = true
  public_network_access_enabled = true
  https_traffic_only_enabled    = true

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

# --- Workload resource groups ----------------------------------------------

resource "azurerm_resource_group" "workload" {
  for_each = var.workload_resource_groups

  name     = each.value
  location = var.location
  tags = merge(local.common_tags, {
    environment = each.key
  })
}

# --- Service-principal grants ----------------------------------------------
# Scoped to the two workload groups only: the pipeline can build and tear
# down its own clusters, and can assign roles there from an explicit
# allow-list, but cannot touch anything else in the subscription.

resource "azurerm_role_assignment" "github_contributor" {
  for_each = azurerm_resource_group.workload

  scope                = each.value.id
  role_definition_name = "Contributor"
  principal_id         = var.github_principal_object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "github_rbac_admin" {
  for_each = azurerm_resource_group.workload

  scope                = each.value.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = var.github_principal_object_id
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
          @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${var.github_principal_object_id}}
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
          @Resource[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${var.github_principal_object_id}}
        )
      )
    )
  CONDITION
  condition_version    = "2.0"
}

# Terraform state read/write for the pipelines (AzureAD auth, no keys).
resource "azurerm_role_assignment" "github_state" {
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.github_principal_object_id
  principal_type       = "ServicePrincipal"
}

# Same grant for human owners: needed to run the local -> remote state
# migration (use_azuread_auth=true) after this stack's first apply.
resource "azurerm_role_assignment" "state_data_admin" {
  for_each = toset(var.state_data_admin_object_ids)

  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = each.value
  principal_type       = "User"
}
