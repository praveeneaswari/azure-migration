terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
  }

  # Remote state — partial configuration. The backend block is deliberately
  # empty here: values are supplied at init time via -backend-config so a
  # single state backend config serves dev/uat/prod/sandbox.
  #
  #   terraform init \
  #     -backend-config="resource_group_name=rg-tfstate-${ENV}" \
  #     -backend-config="storage_account_name=sttfstate${ENV}" \
  #     -backend-config="container_name=tfstate" \
  #     -backend-config="key=${ENV}/landing-zone.tfstate"
  #
  # Bootstrap (once per env, then never again):
  #   az group create -n rg-tfstate-$ENV -l $LOCATION
  #   az storage account create -n sttfstate$ENV -g rg-tfstate-$ENV \
  #     --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
  #     --allow-blob-public-access false
  #   az storage container create -n tfstate \
  #     --account-name sttfstate$ENV --auth-mode login
  #
  # State must be remote before any real apply: on an ephemeral CI runner a
  # local state file means every run starts from empty state against a
  # non-empty subscription.
  backend "azurerm" {}
}

provider "azurerm" {
  resource_provider_registrations = "none"

  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }

    resource_group {
      prevent_deletion_if_contains_resources = var.environment != "sandbox"
    }
  }

  # subscription_id = var.subscription_id # set via ARM_SUBSCRIPTION_ID env var in pipelines
}

provider "azapi" {
  enable_preflight = true
}
