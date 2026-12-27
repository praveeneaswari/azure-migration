# sandbox edge layer — Application Gateway WAF v2 for the two public apps.
# Destroy BEFORE the landing zone (root owns the appgw subnet).
# Certs: Let's Encrypt PFX exported from the cluster into kv-nw-sandbox-233b11
# (secrets tls-nw-staging-app / tls-nw-voting, base64, no password).
#
# Backend addresses are deliberately absent: the ingress Load Balancers are
# INTERNAL and their private IPs are allocated per deployment, so the edge
# pipeline looks them up and writes backend.auto.tfvars (gitignored) before
# planning. Everything else in this file is static.

location  = "malaysiawest"
rg_name   = "rg-nw-sandbox-spoke"
subnet_id = "/subscriptions/233b1170-5d00-410b-819b-ee768b1873e4/resourceGroups/rg-nw-sandbox-spoke/providers/Microsoft.Network/virtualNetworks/vnet-nw-sandbox-spoke/subnets/appgw"

key_vault_id                = "/subscriptions/233b1170-5d00-410b-819b-ee768b1873e4/resourceGroups/rg-nw-sandbox-security/providers/Microsoft.KeyVault/vaults/kv-nw-sandbox-233b11"
github_actions_principal_id = "f7a8585e-530d-4734-95dc-3c982ca04ed2"

# 2x WAF_v2 capacity 1 ≈ $0.52/hr standing — destroyed with the sandbox.
capacity = 1

tags = {
  environment = "sandbox"
  region      = "Southeast Asia"
  location    = "Malaysia"
  layer       = "edge"
  managed_by  = "terraform"
}

gateways = {
  # sample-app + Argo CD UI (hostname unchanged: it just moves from the
  # ingress Load Balancer's public IP onto this gateway's public IP)
  staging = {
    hostname      = "nw-staging-app.malaysiawest.cloudapp.azure.com"
    dns_label     = "nw-staging-app"
    probe_path    = "/healthz"
    tls_secret_id = "/subscriptions/233b1170-5d00-410b-819b-ee768b1873e4/resourceGroups/rg-nw-sandbox-security/providers/Microsoft.KeyVault/vaults/kv-nw-sandbox-233b11/secrets/tls-nw-staging-app"
  }

  # voting app (vote + results), its own hostname and certificate
  voting = {
    hostname      = "nw-voting.malaysiawest.cloudapp.azure.com"
    dns_label     = "nw-voting"
    probe_path    = "/"
    tls_secret_id = "/subscriptions/233b1170-5d00-410b-819b-ee768b1873e4/resourceGroups/rg-nw-sandbox-security/providers/Microsoft.KeyVault/vaults/kv-nw-sandbox-233b11/secrets/tls-nw-voting"
  }
}
