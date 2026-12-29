# Aks multi-cluster environment

A self-contained Terraform + Helm + GitOps pipeline that builds a **dev**
cluster, deploys a simple app to it, and — only if that succeeds — builds a
**prod** cluster and deploys the same app there. After the first run, Git is
the source of truth: each cluster's Argo CD keeps its environment in sync.

Pipeline: `.github/workflows/aks-multi-cluster.yml` — name **"Aks multi-cluster
environment"**.

## Layout

```
aks-multi-cluster/
├── terraform/
│   ├── bootstrap/        # state backend, rg-mcdev/rg-mcprod, SP grants (run ONCE as an owner)
│   ├── modules/cluster/  # one minimal AKS cluster (VNet + subnet + cluster)
│   ├── dev/              # private-only cluster        -> multi-cluster/dev.tfstate
│   └── prod/             # public-API cluster          -> multi-cluster/prod.tfstate
├── gitops/
│   ├── base/             # voting-app workloads (namespace, redis, db, vote, result, worker)
│   ├── dev/              # overlay: catch-all ingress, no TLS (internal LB only)
│   ├── prod/             # overlay: nw-mcprod host + Let's Encrypt TLS (public LB)
│   └── argocd/           # Application CRs, one per cluster
├── scripts/              # install-ingress / install-argocd / apply / wait / verify
└── README.md
```

## Design decisions

| | dev | prod |
|---|---|---|
| Resource group | `rg-mcdev` (bootstrap-created) | `rg-mcprod` (bootstrap-created) |
| Cluster | `aks-mc-dev` | `aks-mc-prod` |
| API server | **private** (System private DNS) | public |
| App entry point | **internal** Azure LB — private IP only | **public** Azure LB, `nw-mcprod.malaysiawest.cloudapp.azure.com` |
| TLS | none (HTTP, reachable only inside the VNet) | Let's Encrypt HTTP-01 via cert-manager |
| Node pool | 1 x `Standard_D2s_v5` (2 vCPU) | 1 x `Standard_D2s_v5` (2 vCPU) |

- **Quota drives the size.** The region allows 4 vCPUs total, so each cluster
  gets exactly one 2-vCPU node. All manifests therefore run with floor CPU
  requests (`cpu: 1m`), and `az aks command invoke` — which needs free
  requests to schedule its helper pod — is the only kubectl access path.
- **Both apps are load balanced.** ingress-nginx runs 2 controller replicas
  behind an Azure Standard Load Balancer on each cluster (internal in dev,
  public in prod). No public IPs exist anywhere in dev.
- **Terraform/Helm only.** Clusters and networks are pure Terraform;
  ingress-nginx, cert-manager and Argo CD are installed from pinned Helm
  charts / upstream manifests rendered by `scripts/*.sh` in CI. No manual
  clicks, no `az aks` defaults left implicit.
- **GitOps after bootstrap.** Each cluster runs Argo CD with an Application
  CR pointing at its overlay (`aks-multi-cluster/gitops/{dev,prod}`),
  auto-sync + prune + self-heal. Pushing a manifest change is enough —
  Argo CD polls the repo every ~3 minutes and reconciles.
- **Gating.** The prod job `needs: dev`, so a failing dev deployment stops
  the pipeline before prod is touched.

## Prerequisites (one-time, run as an Azure owner — not the pipeline SP)

The bootstrap stack creates the state backend, both workload resource
groups, and the service principal's scoped grants. It manages **only what
does not exist yet** — the surviving `github-azure-migration-sandbox`
registration and its OIDC federated credentials are deliberately left
unmanaged (their state was lost in the 2026-12-29 wipe).

```bash
cd aks-multi-cluster/terraform/bootstrap
terraform init -backend=false        # no storage account exists yet — local state first
terraform apply

# then migrate its state into the backend it just created:
terraform init -input=false \
  -backend-config="resource_group_name=rg-tfstate-sandbox" \
  -backend-config="storage_account_name=sttfa260a5e0" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=multi-cluster/bootstrap.tfstate" \
  -backend-config="use_azuread_auth=true"
```

The storage account name is **fixed** (`sttfa260a5e0`) so the existing
GitHub variables `TF_STATE_*` keep working.

## Running

| Trigger | Effect |
|---|---|
| `gh workflow run "Aks multi-cluster environment" --ref main -f operation=deploy` | plan only (safe preview) |
| same + `-f confirm_changes=true` | full build: dev → (on success) prod |
| push to `main` under `aks-multi-cluster/**` | full build automatically (same as confirm) |
| push to `main` under `aks-multi-cluster/gitops/**` only | no pipeline run — Argo CD syncs it within ~3 min |
| `gh workflow run "Aks multi-cluster environment" --ref main -f operation=destroy -f confirm_changes=true` | destroys prod then dev; keeps bootstrap |

Manual runs default to **plan-only**; the `sandbox` GitHub environment holds
the deploy jobs, `sandbox-destroy` holds the teardown job (both match existing
OIDC federated credentials — no new secrets needed).

## State

| Key | Contents |
|---|---|
| `multi-cluster/bootstrap.tfstate` | state RG + account + container, `rg-mcdev`, `rg-mcprod`, SP grants |
| `multi-cluster/dev.tfstate` | `vnet-mc-dev`, `aks-mc-dev` (+ Network Contributor binding) |
| `multi-cluster/prod.tfstate` | `vnet-mc-prod`, `aks-mc-prod` (+ Network Contributor binding) |

If Azure is ever wiped again, re-run the bootstrap first (see above); if the
surviving app registration was deleted too, recreate it with
`infra/terraform/github-oidc` or the `az ad` commands in that stack's README
history before running CI.

## Cost

Two Free-tier AKS control planes + 2 x D2s_v5 + 2 load balancers ≈ **$0.45/hr**
(~$11/day) while running. Nothing here auto-expires — run the destroy
dispatch when you are done (the scheduled `Sandbox expiration cleanup`
workflow only knows about the old landing zone, not this environment).

## Endpoints after a successful run

- dev: `http://<internal-lb-ip>/` — only reachable from inside `vnet-mc-dev`
  (or via `az aks command invoke`)
- prod: `https://nw-mcprod.malaysiawest.cloudapp.azure.com/` (ballot) and
  `.../results` (live tally)
