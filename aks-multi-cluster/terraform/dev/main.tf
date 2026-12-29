# ---------------------------------------------------------------------------
# Dev environment — first half of the "Aks multi-cluster environment"
# pipeline. One D2s_v5 system node (2 of the region's 4 vCPUs), private API
# server, no public IPs of any kind: the only way in is `az aks command
# invoke`, the only way to reach the app is the internal Load Balancer.
# ---------------------------------------------------------------------------

locals {
  name_prefix = "mc-dev"

  tags = merge(var.tags, {
    environment = "dev"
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
  vnet_cidr        = "172.25.0.0/16" # docs/02 reserved block (172.22-172.28)
  node_subnet_cidr = "172.25.0.0/24"
  pod_cidr         = "172.24.0.0/16" # overlay range, cluster-internal only
  private_cluster  = true            # dev answers only on private IPs
}
