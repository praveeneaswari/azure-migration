# ---------------------------------------------------------------------------
# Dev stack — private-only cluster (see README.md). Partial backend
# configuration: values arrive at init time via -backend-config so the same
# code serves a local first run and CI.
#
#   terraform init -input=false \
#     -backend-config="resource_group_name=rg-tfstate-sandbox" \
#     -backend-config="storage_account_name=sttfa260a5e0" \
#     -backend-config="container_name=tfstate" \
#     -backend-config="key=multi-cluster/dev.tfstate" \
#     -backend-config="use_azuread_auth=true" \
#     -backend-config="use_oidc=true"
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
}
