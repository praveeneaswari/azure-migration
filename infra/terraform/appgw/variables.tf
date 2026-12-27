variable "location" {
  type    = string
  default = "malaysiawest"
}

variable "name_prefix" {
  type        = string
  default     = "nw-sandbox"
  description = "Prefix for gateway/IP/identity names — one suffix per app keeps them unique."
}

variable "rg_name" {
  type        = string
  description = "Resource group owning the appgw subnet (the spoke RG)."
}

variable "subnet_id" {
  type        = string
  description = "appgw subnet id — gateways need a dedicated /24 (docs/02 §3)."
}

variable "key_vault_id" {
  type        = string
  description = "Key Vault holding the TLS PFX secrets and the pipeline secrets."
}

variable "github_actions_principal_id" {
  type        = string
  description = "Object id of the GitHub Actions service principal (secrets officer for pipeline secrets)."
}

variable "capacity" {
  type        = number
  default     = 1
  description = "WAF_v2 capacity units per gateway (~$0.25/hr fixed + per unit — docs/08)."
}

variable "tags" {
  type    = map(string)
  default = {}
}

# One gateway per public hostname: Azure Application Gateway exposes a single
# frontend public IP, so two DNS labels (two apps) require two gateways.
# Backend addresses are NOT part of this map: the ingress Load Balancers are
# internal and their private IPs are allocated per deployment, so they are
# injected at runtime (backend.auto.tfvars, written by the edge pipeline)
# instead of being committed.
variable "gateways" {
  description = "Map of gateway instances, keyed by app name."
  type = map(object({
    hostname      = string # 443 listener host, also the Host header sent upstream
    dns_label     = string # public DNS label on the gateway's own public IP
    probe_path    = string # backend health probe path
    tls_secret_id = string # resource id of the KV secret holding a base64 PFX
  }))

  validation {
    condition     = length(var.gateways) > 0
    error_message = "At least one gateway must be defined."
  }
}

# Runtime backend addresses — { "staging" = "<ip>", "voting" = "<ip>" }.
# Written to backend.auto.tfvars by .github/workflows/appgw.yml, which looks
# the internal Load Balancer IPs up from the cluster. Every gateway key must
# be present, so a stale/missing lookup fails at plan time.
variable "backend_ips" {
  description = "Private IP of each app's internal ingress Load Balancer, keyed like gateways."
  type        = map(string)

  validation {
    condition = alltrue([
      for k in keys(var.gateways) : contains(keys(var.backend_ips), k) && var.backend_ips[k] != ""
    ])
    error_message = "backend_ips must contain a non-empty entry for every gateway key."
  }
}
