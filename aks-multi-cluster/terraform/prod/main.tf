# ---------------------------------------------------------------------------
# Prod environment — runs only after the dev job succeeds ("if everything
# goes well then move it to the prod cluster"). One D2s_v5 system node (the
# other 2 of the region's 4 vCPUs), public API server; the app itself is
# published by the GitOps layer through a public ingress-nginx Load
# Balancer with the nw-mcprod DNS label.
# ---------------------------------------------------------------------------

locals {
  name_prefix = "mc-prod"

  tags = merge(var.tags, {
    environment = "prod"
    region      = var.location == "malaysiawest" ? "Southeast Asia" : var.location
    location    = var.location == "malaysiawest" ? "Malaysia" : var.location
  })
}

module "cluster" {
  source = "../modules/cluster"

  name_prefix      = local.name_prefix
  location         = var.location
  rg_name          = var.resource_group_name
  tags             = local.tags
  vnet_cidr        = "172.26.0.0/16" # docs/02 reserved block (172.22-172.28)
  node_subnet_cidr = "172.26.0.0/24"
  pod_cidr         = "172.28.0.0/16" # overlay range, cluster-internal only
  private_cluster  = false           # prod API server reachable for ops
}
