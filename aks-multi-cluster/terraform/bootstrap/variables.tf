variable "location" {
  type    = string
  default = "malaysiawest"
}

# Must match the GitHub Actions repository variables TF_STATE_* so every
# workflow's -backend-config keeps pointing at the right place.
variable "state_resource_group_name" {
  type    = string
  default = "rg-tfstate-sandbox"
}

variable "state_storage_account_name" {
  type        = string
  default     = "sttfa260a5e0"
  description = "Globally-unique, fixed name — recreated after a full wipe without breaking CI variables."
}

# Resource groups the pipelines deploy into. They are created here (as the
# owner) so the service principal only ever needs RG-scoped grants, exactly
# like the original bootstrap did for the landing-zone groups.
variable "workload_resource_groups" {
  type = map(string)
  default = {
    dev  = "rg-mcdev"
    prod = "rg-mcprod"
  }
}

# Service principal that GitHub Actions assumes via OIDC
# (app registration github-azure-migration-sandbox). The object ID, not the
# app ID, is what role assignments bind to.
variable "github_principal_object_id" {
  type        = string
  default     = "f7a8585e-530d-4734-95dc-3c982ca04ed2"
  description = "Object ID of the github-azure-migration-sandbox service principal."
}

# Human owners who must be able to migrate/read/write Terraform state from a
# workstation with Azure AD auth (Owner alone has no storage data-plane
# rights). Add your own object ID here if you take over the subscription.
variable "state_data_admin_object_ids" {
  type = list(string)
  default = [
    "64531c56-1883-42ad-b54d-e21ce9d74c71", # praveen (Owner)
  ]
  description = "User object IDs granted Storage Blob Data Contributor on the state account."
}
