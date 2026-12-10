variable "subscription_id" {
  description = "Subscription that hosts the sandbox and remote Terraform state."
  type        = string
}

variable "tenant_id" {
  description = "Microsoft Entra tenant containing the GitHub OIDC application."
  type        = string
}

variable "location" {
  description = "Region for the small Terraform state resource group."
  type        = string
  default     = "malaysiawest"
}

variable "sandbox_org" {
  description = "Organization prefix used in sandbox resource group names."
  type        = string
  default     = "nw"
}

variable "sandbox_tags" {
  description = "Base tags applied to bootstrap-managed sandbox resource groups."
  type        = map(string)
  default = {
    workload           = "landing-zone"
    costcenter         = "sandbox-free-tier"
    owner              = "praveen"
    dataclassification = "internal"
    managedby          = "terraform"
  }
}

variable "github_repository" {
  description = "GitHub repository in owner/name form."
  type        = string
  default     = "praveeneaswari/azure-migration"
}

variable "bootstrap_principal_type" {
  description = "Whether the interactive bootstrap principal is a User or ServicePrincipal."
  type        = string
  default     = "User"

  validation {
    condition     = contains(["User", "ServicePrincipal"], var.bootstrap_principal_type)
    error_message = "bootstrap_principal_type must be User or ServicePrincipal."
  }
}
