# ---------------------------------------------------------------------------
# Bootstrap stack for the multi-cluster environment.
#
# The first-ever run has no backend yet (this stack creates it), so it runs
# against LOCAL state with the backend block temporarily removed from this
# file. After that apply, restore `backend "azurerm" {}` and migrate:
#
#   terraform init -input=false \
#     -backend-config="resource_group_name=rg-tfstate-sandbox" \
#     -backend-config="storage_account_name=sttfa260a5e0" \
#     -backend-config="container_name=tfstate" \
#     -backend-config="key=multi-cluster/bootstrap.tfstate" \
#     -backend-config="use_azuread_auth=true"
#
# Run this stack as a human owner (not the GitHub service principal): it
# grants the pipeline its permissions, so it cannot run with them.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {}
}

provider "azurerm" {
  features {}
}
