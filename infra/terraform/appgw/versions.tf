terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # Remote state — partial configuration (same pattern as root) but a
  # SEPARATE state key: the edge layer is applied and destroyed on its own,
  # so a WAF rollout never re-runs the landing-zone plan. Destroy order is
  # edge FIRST, then root (the gateways sit in the root-managed appgw subnet).
  #
  #   terraform init \
  #     -backend-config="resource_group_name=rg-tfstate-sandbox" \
  #     -backend-config="storage_account_name=sttfa260a5e0" \
  #     -backend-config="container_name=tfstate" \
  #     -backend-config="key=edge/appgw.tfstate" \
  #     -backend-config="use_azuread_auth=true" \
  #     -backend-config="use_oidc=true"
  backend "azurerm" {}
}

provider "azurerm" {
  resource_provider_registrations = "none"

  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }
}
