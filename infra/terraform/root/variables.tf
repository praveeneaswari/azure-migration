# ---------------------------------------------------------------------------
# Root module inputs — one value file per environment in envs/
# ---------------------------------------------------------------------------

variable "environment" {
  description = "dev | uat | prod | sandbox (sandbox = free-tier trial, see SANDBOX.md)"
  type        = string
  validation {
    condition     = contains(["dev", "uat", "prod", "sandbox"], var.environment)
    error_message = "environment must be dev, uat, prod or sandbox."
  }
}

variable "deploy_firewall" {
  description = "Deploy Azure Firewall. OFF in sandbox + dev/uat by default (cost audit, docs/08 §2) — ~$840/mo; enable briefly for test windows then off. ON in prod."
  type        = bool
  default     = true
}

variable "deploy_connectivity" {
  description = "Deploy S2S VPN gateway. OFF in sandbox + dev/uat by default (cost audit, docs/08 §2) — ~$137/mo, 30-45 min to create; enable briefly for hybrid test windows. ON in prod."
  type        = bool
  default     = true
}

variable "deploy_apim" {
  description = "Deploy API Management (the AWS API Gateway equivalent — docs/10). Default ON: the Consumption SKU bills per call only, so idle cost is $0."
  type        = bool
  default     = true
}

variable "admin_group_object_ids" {
  description = "Additional Entra ID group object IDs granted AKS cluster administrator; the Terraform caller also receives cluster-scoped AKS RBAC Cluster Admin."
  type        = list(string)
  default     = []
}

variable "deploy_appgw" {
  description = "Deploy Application Gateway WAF v2 — the customer-facing public frontend (docs/02 §7). OFF in sandbox/dev/uat by default (cost audit, docs/08 §2) — WAF_v2 ≈ $150-200/mo standing. ON in prod."
  type        = bool
  default     = true
  validation {
    condition     = var.environment != "sandbox" || !var.deploy_appgw
    error_message = "The sandbox must use the Container Apps managed HTTPS endpoint; Application Gateway's IP listener uses a self-signed certificate."
  }
}

variable "deploy_dns" {
  description = "Deploy the public DNS zone + records (docs/02 §6). ~$0.90/mo per zone — OFF in sandbox only."
  type        = bool
  default     = true
}

variable "deploy_agic" {
  description = "Let AGIC own the App Gateway's routing from AKS Ingress objects (docs/03 §2). Requires deploy_appgw + compute_options.aks. Default OFF: AGIC takes over listeners/rules, so the platform rules (VMSS backend, 80->443) are dropped — one routing owner per gateway."
  type        = bool
  default     = false
  validation {
    condition     = !var.deploy_agic || (var.deploy_appgw && var.compute_options.aks)
    error_message = "deploy_agic needs deploy_appgw = true and compute_options.aks = true (AGIC binds to an existing gateway)."
  }
}

variable "deploy_aks_app_routing" {
  description = "Enable the AKS-managed Gateway API application routing implementation."
  type        = bool
  default     = false
}

variable "deploy_aks_private_app_endpoint" {
  description = "Create private DNS for the sample app's internal load balancer."
  type        = bool
  default     = false
}

variable "aks_app_routing_private_ip" {
  description = "Reserved private frontend IP for the AKS sample app."
  type        = string
  default     = ""

  validation {
    condition     = var.aks_app_routing_private_ip == "" || can(cidrhost("${var.aks_app_routing_private_ip}/32", 0))
    error_message = "aks_app_routing_private_ip must be empty or a valid IPv4 address."
  }
}

variable "deploy_aks_public_ingress" {
  description = "Expose AKS workloads publicly via NGINX Ingress + cert-manager (Let's Encrypt) on a public LoadBalancer."
  type        = bool
  default     = false
}

variable "aks_public_dns_label" {
  description = "Azure public IP DNS label (<label>.<location>.cloudapp.azure.com) used when deploy_dns is false."
  type        = string
  default     = ""

  validation {
    condition     = var.aks_public_dns_label == "" || can(regex("^[a-z][a-z0-9-]{1,61}[a-z0-9]$", var.aks_public_dns_label))
    error_message = "aks_public_dns_label must be empty or a valid 3-63 character lowercase Azure DNS label."
  }
}

variable "aks_public_ingress_subdomain" {
  description = "Subdomain under dns_zone_name when deploy_dns = true and deploy_aks_public_ingress = true."
  type        = string
  default     = "staging"
}

variable "aks_public_lb_nodeports" {
  description = "NodePorts open to the Internet for the public AKS ingress LoadBalancers (sample app + voting app)."
  type        = list(string)
  default     = ["30080", "30443"]
}

variable "aks_ingress_public_ip" {
  description = "Optional static public IP of the AKS ingress LoadBalancer to register in Azure DNS when deploy_dns = true."
  type        = string
  default     = ""

  validation {
    condition     = var.aks_ingress_public_ip == "" || can(cidrhost("${var.aks_ingress_public_ip}/32", 0))
    error_message = "aks_ingress_public_ip must be empty or a valid IPv4 address."
  }
}

variable "location" {
  description = "Primary Azure region (primary region for all envs; DR uses paired region)."
  type        = string
  default     = "malaysiawest"
}

variable "dr_location" {
  description = "Azure paired region for DR references."
  type        = string
  default     = "eastasia"
}

variable "org" {
  description = "Organisation prefix used in resource names (e.g. nw for Northwind Retail)."
  type        = string
  default     = "nw"
}

variable "tags" {
  description = "Base tags applied to every resource."
  type        = map(string)
  default = {
    workload           = "landing-zone"
    dataclassification = "internal"
    managedby          = "terraform"
  }
}

# --- Address plan (docs/02 §2) -------------------------------------------

variable "hub_cidr" {
  description = "Hub VNet CIDR for this environment."
  type        = string
}

variable "spoke_cidr" {
  description = "Application spoke VNet CIDR for this environment."
  type        = string
}

variable "pod_overlay_cidr" {
  description = "AKS pod overlay CIDR (Azure CNI Overlay) for this environment."
  type        = string
}

variable "onprem_cidrs" {
  description = "On-premises address space(s)."
  type        = list(string)
  default     = ["10.0.0.0/8", "192.168.0.0/16"]
}

# --- Subnet CIDRs (docs/02 §2) -------------------------------------------

variable "subnets" {
  description = "Subnet CIDRs keyed by name (hub_* for hub, spoke_* for spoke)."
  type = object({
    hub_firewall    = string # must be delegated name AzureFirewallSubnet
    hub_gateway     = string # GatewaySubnet
    hub_bastion     = string # AzureBastionSubnet
    hub_shared      = string
    spoke_appgw     = string
    spoke_aks_nodes = string
    spoke_cae       = string
    spoke_appsvc    = string
    spoke_data      = string
    spoke_mgmt      = string
    spoke_workloads = string
  })
}

# --- Compute options (docs/03 — decision deferred; flags gate modules) ----

variable "compute_options" {
  description = "Enable/disable compute platforms. All four ship; management decides after pilot."
  type = object({
    aks           = bool
    containerapps = bool
    appservice    = bool
    vmss          = bool
  })
  default = {
    aks           = true
    containerapps = true
    appservice    = true
    vmss          = true
  }
}

# --- SKU / sizing knobs (budget guardrails) ------------------------------

variable "firewall_sku" {
  description = "Azure Firewall SKU: Standard | Premium (Premium enables IDPS + TLS inspection)."
  type        = string
  default     = "Standard"
  validation {
    condition     = contains(["Standard", "Premium"], var.firewall_sku)
    error_message = "firewall_sku must be Standard or Premium."
  }
}

variable "vpn_gw_sku" {
  type    = string
  default = "VpnGw1"
}

variable "vm_sku" {
  description = "Default VM size for shared servers / rehost VMSS."
  type        = string
  default     = "Standard_D4s_v5"
}

# --- SSH access for Linux compute -------------------------------------------
# One knob for every Linux host this stack builds: standalone VMs, VM scale
# sets and AKS node pools all read from it. A newly added compute module only
# has to accept `ssh_admin_username` + `ssh_public_key` and forward them here.
#
#   ssh = { public_key = "ssh-rsa AAAA... ci@runner" }  # bring your own key
#   ssh = {}                                            # mint one at apply
#
# When public_key is null a fresh RSA-4096 pair is generated during apply and
# the private half is exposed on the `ssh_private_key` output (sensitive).
# Never build Linux compute without an explicit key: AKS with no linux_profile
# auto-generates one and DISCARDS the private half, which is how a cluster ends
# up with node VMs nobody holds the key for.

variable "ssh" {
  description = "SSH settings applied at build time to every Linux compute resource (VM, VMSS, AKS node pools)."
  type = object({
    admin_username = optional(string, "azureadmin")
    public_key     = optional(string, null)
  })
  default = {}

  validation {
    condition     = var.ssh.public_key == null || can(regex("^ssh-(rsa|ed25519) |^ecdsa-sha2-", var.ssh.public_key))
    error_message = "ssh.public_key must be an OpenSSH public key (ssh-rsa / ssh-ed25519 / ecdsa-sha2-*)."
  }
}

variable "aks_node_count" {
  type    = number
  default = 3
}

variable "aks_vm_size" {
  type    = string
  default = "Standard_D4s_v5"
}

variable "appsvc_plan_sku" {
  type    = string
  default = "P1v3"
}

variable "container_image" {
  description = "Image tag in the sandbox ACR; empty uses the initial reference image."
  type        = string
  default     = ""
}

variable "container_port" {
  description = "HTTP port exposed by the Container App image."
  type        = number
  default     = 8080
}

variable "container_probe_path" {
  description = "HTTP path used by Container Apps readiness and liveness probes."
  type        = string
  default     = "/healthz"
}

variable "deployment_id" {
  description = "CI run ID used to reset the sandbox's three-hour expiration."
  type        = string
  default     = "manual"
}

variable "github_actions_principal_id" {
  description = "Object ID of the GitHub Actions OIDC service principal allowed to push sandbox images."
  type        = string
  default     = ""

  validation {
    condition     = var.github_actions_principal_id == "" || can(regex("^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$", var.github_actions_principal_id))
    error_message = "github_actions_principal_id must be empty or a valid object ID."
  }
}

variable "apim_sku" {
  description = "API Management tier (docs/10 §4): Consumption (default, $0 idle) | Developer | Basic | Standard (prod) | Premium."
  type        = string
  default     = "Consumption"
  validation {
    condition     = contains(["Consumption", "Developer", "Basic", "Standard", "Premium"], var.apim_sku)
    error_message = "apim_sku must be Consumption, Developer, Basic, Standard or Premium."
  }
}

variable "apim_capacity" {
  description = "APIM units (ignored for Consumption). Prod runs 1 unit by default."
  type        = number
  default     = 1
}

# --- Public frontend (docs/02 §6/§7) --------------------------------------

variable "dns_zone_name" {
  description = "Public DNS zone apex (fill in per environment — the registrar delegates here)."
  type        = string
  default     = "example.com"
}

variable "appgw_hostname" {
  description = "Public hostname served by the gateway. Null = www.<dns_zone_name>; empty = hostless listener for a sandbox IP endpoint."
  type        = string
  default     = null
}

variable "appgw_capacity" {
  description = "WAF_v2 capacity units (billed per hour — docs/08). 1 = smallest."
  type        = number
  default     = 1
}

# --- Connectivity mode ---------------------------------------------------

variable "connectivity_mode" {
  description = "vpn = S2S VPN now; expressroute = ER gateway coexists (docs/02 §5)."
  type        = string
  default     = "vpn"
  validation {
    condition     = contains(["vpn", "expressroute"], var.connectivity_mode)
    error_message = "connectivity_mode must be vpn or expressroute."
  }
}

variable "onprem_asn" {
  description = "On-premises BGP ASN (placeholder — confirm with network team)."
  type        = number
  default     = 65001
}

# --- Security toggles ----------------------------------------------------

variable "defender_plans" {
  description = "Enable Defender plans per resource type (docs/05 §1)."
  type = object({
    virtual_machines   = bool
    containers         = bool
    app_services       = bool
    storage_accounts   = bool
    key_vaults         = bool
    sql_servers        = bool
    kubernetes_service = bool
    container_registry = bool
    dns                = bool
    cloud_posture      = bool
  })
  default = {
    virtual_machines   = true
    containers         = true
    app_services       = true
    storage_accounts   = true
    key_vaults         = true
    sql_servers        = true
    kubernetes_service = true
    container_registry = true
    dns                = true
    cloud_posture      = true
  }
}
