# ---------------------------------------------------------------------------
# Prod stack — second half of the "Aks multi-cluster environment" pipeline,
# gated on a successful dev deployment. Same shape as dev but with a public
# API server and (via the GitOps layer) a public Load Balancer + Let's
# Encrypt certificate.
#
#   terraform init -input=false \
#     -backend-config="resource_group_name=rg-tfstate-sandbox" \
#     -backend-config="storage_account_name=sttfa260a5e0" \
#     -backend-config="container_name=tfstate" \
#     -backend-config="key=multi-cluster/prod.tfstate" \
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
