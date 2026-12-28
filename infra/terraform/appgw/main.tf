# ---------------------------------------------------------------------------
# edge — Application Gateway WAF v2 standing in front of the two public
# sandbox apps (docs/02 §7): internet terminates on the gateway, never on a
# workload. Each gateway keeps one app's hostname:
#
#   nw-staging-app.<region>.cloudapp.azure.com -> LB #1 (sample-app + /argocd)
#   nw-voting.<region>.cloudapp.azure.com      -> LB #2 (voting app)
#
# Why two gateways: a gateway has exactly one frontend public IP, and a DNS
# label is unique per region — so two hostnames need two gateways.
#
# Backend path: gateway (443, WAF Prevention) -> the app's INTERNAL ingress
# Load Balancer :443 with the public hostname rewritten as the Host header,
# so the ingress still routes to the right virtual host. The Load Balancers
# are internal because the subscription allows only 3 public IPs per region
# (AKS outbound SNAT + the two gateway frontends already consume them) — the
# gateway is consequently the only public entry point. TLS to the backend is
# the ingress-nginx default certificate; end-to-end TLS for the client
# terminates on the gateway with the Let's Encrypt cert exported from the
# cluster into Key Vault (base64 PFX, no password).
#
# This stack is deliberately separate from root: sandbox.tfvars forbids
# deploy_appgw in the landing zone, and a separate state key lets the edge
# layer be applied/destroyed independently (destroy BEFORE root — the
# gateways live in the root-managed appgw subnet).
# ---------------------------------------------------------------------------

module "gateway" {
  source   = "../modules/appgateway"
  for_each = var.gateways

  name_prefix = "${var.name_prefix}-${each.key}"
  location    = var.location
  rg_name     = var.rg_name
  tags        = var.tags

  subnet_id = var.subnet_id
  capacity  = var.capacity

  # listener + backend Host header + probe host all share the public hostname
  hostname          = each.value.hostname
  dns_label         = each.value.dns_label
  backend_host_name = each.value.hostname

  # internal ingress Load Balancer address (private, injected at runtime)
  backend_addresses = [var.backend_ips[each.key]]
  backend_port      = 443
  backend_protocol  = "Https"
  # Azure requires the probe protocol to match the backend setting exactly
  probe_protocol = "Https"
  probe_path     = each.value.probe_path

  # Let's Encrypt PFX exported from cert-manager (scripts + appgw.yml keep it fresh)
  tls_secret_id = each.value.tls_secret_id
  key_vault_id  = var.key_vault_id
}

# NOTE: no Key Vault role assignment for the pipeline identity lives here.
# The landing-zone stack (module.security.kv_secrets_officer) already grants
# Key Vault Secrets Officer to the deploying identity — which in CI is the
# very principal this stack used to target — so a second identical assignment
# fails the apply with RoleAssignmentExists (409). The pipeline provably
# holds the grant before the edge runs: the sandbox and Argo CD workflows
# already write to this vault (TLS PFX exports, argocd secrets) as that
# identity, and this workflow's own export step succeeds on that basis.
