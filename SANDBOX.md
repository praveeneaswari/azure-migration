# SANDBOX — Azure Free-Tier Trial Environment

**Goal:** run a temporary Terraform sandbox using the Free Trial credit
(**USD 200 for 30 days**) in Azure's **Malaysia West** region in Kuala Lumpur
(`malaysiawest`, in the Southeast Asia geography), `envs/sandbox.tfvars`, and
the reserved address ranges from docs/02 §2: hub `172.22.0.0/16`, spoke
`172.23.0.0/16`, pods `172.24.0.0/16`. The current AKS-only run has no
automated teardown; manually destroy it after the demo.

---

## 1. Create the free account (must be done by you — ~10 min)

I can't create accounts for you: Microsoft requires your identity, phone
verification, and card verification (not charged on the free plan). Steps:

1. Go to **https://azure.microsoft.com/free/** → **Start free**.
2. Sign in with a Microsoft account (or create one).
3. Enter phone verification code, then card details (identity check — the
   free plan does not charge; you can remove the card after setup if you like).
4. Choose subscription: **Pay-As-You-Go free trial** → activates the $200
   credit for 30 days. Set the billing contact to yourself.
5. Finish setup → Azure portal opens at **portal.azure.com**.

**Then on this machine:**

```powershell
winget install Microsoft.AzureCLI --accept-package-agreements   # az CLI
winget install HashiCorp.Terraform --accept-package-agreements   # terraform
az login                                                          # opens browser
az account set --subscription <your-subscription-id>
```

## 2. Cost guardrails

| Component | Cost | Why it stays on |
|---|---|---|
| AKS (2 × Standard_D2s_v5) | About **$0.216/hour** for VM compute; load balancer, logs, and egress are additional | Fixed two-node demo cluster; Free control-plane tier |
| ACR Standard | Billed while retained | Stores the sample image |
| Log Analytics / App Insights | Ingestion and retention may incur charges | Monitoring |
| Terraform state storage | Small, persistent storage charge | Kept for subsequent runs |

These are estimates, not a guarantee or a complete quote; Azure pricing lookup
did not return regional SKU prices during setup. The optional $150 monthly
budget sends 80%/100% notifications and **does not stop deployment or
charges**; it is not currently provisioned. The Free Trial spending limit is
the only billing-level cap; verify that it is active before applying. The
current AKS-only run records a **72-hour expiry** (`sandbox_expires_at` in
Terraform state), and the scheduled `sandbox-cleanup` workflow destroys the
sandbox automatically when that time passes; use `operation=destroy` in
`sandbox.yml` to destroy it immediately.

The prior bootstrap and sandbox resources were destroyed and the sandbox was
rebuilt on 2026-12-26. Its 72-hour expiry is enforced by the scheduled
`sandbox-cleanup` workflow, which reads `sandbox_expires_at` from Terraform
state and runs the destroy plan when the deadline passes.

> dev/uat run the same cost discipline on a schedule: P4 stops their AKS/VMSS
> every Friday 20:00 SGT and starts it Monday 08:00 SGT — full audit and
> savings in [docs/08-Cost-Governance.md](docs/08-Cost-Governance.md).

The AKS sandbox configuration uses one fixed-size system pool (two nodes),
disables autoscaling, and omits the separate user pool to stay within the
subscription's four-vCPU Dsv5 quota. `Standard_D2s_v5` is unavailable in
Malaysia West zone 2 for this subscription, so the nodes use zones 1 and 3.
The sandbox uses a 64-GiB managed OS disk because this VM size does not support
ephemeral OS disks.
The cluster API is private, with local accounts disabled and Azure Policy
enabled. Manage it through Azure's authenticated `az aks command invoke` path;
direct `kubectl` from a machine outside the VNet will not connect. The hourly
VM price is an estimate, not a quote for the entire sandbox.

The [AKS sandbox CI/CD workflow](.github/workflows/aks-cicd.yml) runs tests and
Trivy image scans on pull requests, then builds, pushes, and deploys a
digest-pinned image on `main` or by manual dispatch, using GitHub OIDC. The
`sandbox` GitHub Environment restricts deployments to `main` and the temporary
`copilot/aks-sandbox-private-https` branch. The dedicated OIDC identity has
Reader and AcrPush on the ACR, Contributor scoped to this AKS cluster for
command invocation, and Azure Kubernetes Service RBAC Writer scoped only to the
`app` namespace. It has no access to the rest of the sandbox resource groups
or Terraform state. The restricted `app` namespace is provisioned by the
interactive operator and is intentionally not managed by the deployment
identity. The workflow expects the `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`,
`AZURE_SUBSCRIPTION_ID`, and `ACR_NAME` repository variables. It uses
`az aks command invoke` to reach the private API without adding a billed
runner; Microsoft documents this path as unsuitable for production automation.
For a long-lived deployment pipeline, move the runner into the VNet. AKS nodes
use their managed identity to pull images from ACR.

The sample app is exposed publicly via an AKS NGINX Ingress Controller (`LoadBalancer` service with Azure public DNS label `nw-staging-app`, pinned NodePorts `30080`/`30443`) at `https://nw-staging-app.malaysiawest.cloudapp.azure.com`. TLS is terminated at NGINX Ingress using a publicly trusted Let's Encrypt certificate issued automatically by `cert-manager` (`ClusterIssuer` `letsencrypt-prod` via HTTP-01), with no self-signed certificates and no private IP (`172.23.15.250`). To switch to a custom domain in Azure DNS later, set `deploy_dns = true`, `dns_zone_name = "<your-domain>"`, and `aks_ingress_public_ip = "<lb-ip>"` in `infra/terraform/root/envs/sandbox.tfvars`, delegate the registrar NS records to `terraform output dns_name_servers`, and set `APP_HOSTNAME` to `staging.<your-domain>`. Run `scripts/bootstrap-aks-ingress.sh` (or the `sandbox.yml` workflow) as cluster-admin once after `terraform apply` to install `ingress-nginx`, `cert-manager`, and the `letsencrypt-prod` `ClusterIssuer`. The Gateway API add-on remains disabled because its control-plane replicas exceed the sandbox's available CPU quota.

## 3. Optional resources (OFF by default)

| Piece | Run-rate | Sandbox hourly cost |
|---|---|---|
| Azure Firewall Standard | ~$840/mo | **~$1.15/hr** |
| S2S VPN Gateway VpnGw1 | ~$137/mo | **~$0.19/hr** |
| Application Gateway WAF_v2 | ~$150–200/mo estimate | Not deployed in the sandbox |
| Public DNS zone | ~$0.90/mo | **~$0.0013/hr** |
| VMSS (2× D2s_v5) | ~$50/mo | **~$0.19/hr** |

The current AKS-only sandbox leaves Container Apps, App Service, VMSS, API
Management, Application Gateway, custom public DNS, Firewall, and VPN disabled.
The sample app is exposed publicly over HTTPS via NGINX Ingress + `cert-manager`
(Let's Encrypt) using the Azure public DNS label
`nw-staging-app.malaysiawest.cloudapp.azure.com`.

Rule of thumb: keep each demo under 4 hours ≈ **< $5 per piece**. $200 credit
covers the always-on slice plus ~15 short demos of everything.

## 4. Bootstrap and deploy (Terraform)

Authenticate normally with `az login` (do not bypass tenant security settings).
Then bootstrap the OIDC application, sandbox resource groups, subscription
policy definitions, budget alert, and remote state with Terraform. The human
operator creates subscription-scoped prerequisites; GitHub Actions receives
only resource-group-scoped permissions for the sandbox plus access to its
Terraform state. On the first run only, initialize locally, apply, then
migrate the bootstrap state to the new Azure Storage backend:

```powershell
cd infra\terraform\github-oidc
terraform init -backend=false
terraform plan -var="subscription_id=<subscription-id>" -var="tenant_id=<tenant-id>"
terraform apply -var="subscription_id=<subscription-id>" -var="tenant_id=<tenant-id>"
terraform init -migrate-state `
  -backend-config="resource_group_name=$(terraform output -raw state_resource_group_name)" `
  -backend-config="storage_account_name=$(terraform output -raw state_storage_account_name)" `
  -backend-config="container_name=tfstate" `
  -backend-config="key=bootstrap/sandbox.tfstate" `
  -backend-config="use_azuread_auth=true"
```

For a full bootstrap-managed GitHub Actions setup, copy the bootstrap outputs
into GitHub repository **Variables**:
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
`TF_STATE_RESOURCE_GROUP`, and `TF_STATE_STORAGE_ACCOUNT`. For a private
repository, GitHub Pro or a supporting
organization plan is required to restrict deployments to `main` and add a
required reviewer to `sandbox`. Configure `sandbox-plan`, `sandbox`, and
`sandbox-destroy` only after those protections are available; do not substitute
an unprotected environment.
The OIDC identity has Contributor and Role Based Access Control Administrator
on the four sandbox resource groups, Resource Policy Contributor only on the
sandbox spoke group, and Storage Blob Data Contributor on the state account.
It has no subscription-wide deployment role. The budget and custom policy
definitions are provisioned by the interactive bootstrap principal.

This sandbox run provisions AKS and its shared landing-zone dependencies only.
The sample app is deployed separately using the AKS CI/CD workflow. ACR Tasks
are not available in Malaysia West, so image builds run on a GitHub hosted
runner and push directly to ACR.

The prior sandbox and bootstrap resources were destroyed before this run. The
remote state account, sandbox resource groups, and three required subscription
policy definitions have been recreated, and the AKS-only sandbox is now
deployed. The dedicated GitHub OIDC identity for sample-app deployment is
restored, but the budget alert and scheduled cleanup are not configured. Check
`terraform output -raw sandbox_expires_at` and manually run `terraform destroy`
before that time.

Use Terraform locally with the remote backend. Run
`terraform plan -var-file=envs/sandbox.tfvars`, review the complete plan, and
only then apply. The plan includes AKS and its shared landing-zone dependencies,
not just the cluster resource.

### SSH access to Linux compute

Every Linux host this stack builds — standalone VMs, VM scale sets, AKS node
pools — takes its credentials from the single `ssh` block in the env tfvars
(`root/variables.tf`). A newly added compute module only has to accept
`ssh_admin_username` + `ssh_public_key` and forward them, and it inherits key
management for free.

`sandbox.tfvars` pins your own public key, so the matching private key
(`ssh-rsa.pem`) authenticates everywhere the stack builds Linux. Any other env
that leaves `public_key` unset gets a fresh RSA-4096 pair minted at apply time —
export the private half straight away, because it also lives in state:

```powershell
terraform output -raw ssh_private_key > key.pem
icacls key.pem /inheritance:r /grant:r "$env:USERNAME:R"   # Windows OpenSSH refuses an over-permissive key
```

Never build Linux compute without an explicit key: AKS with no `linux_profile`
generates its own pair and discards the private half, which leaves node VMs
nobody holds the key for.

## 5. Demo toggles (enable → show → turn OFF again)

Edit `sandbox.tfvars` — flip a flag, apply, demo,
flip back, apply (this destroys the demo resource). AKS is enabled for the
current run; change `aks` to `false` when you no longer need the cluster:

```hcl
deploy_firewall     = true   # $1.15/hr — show Firewall policy, IDPS, UDR egress
deploy_connectivity = true   # $0.19/hr — show VPN gateway (30–45 min to create!)
compute_options = { aks = true, ... }            # two fixed D2s_v5 nodes; ~ $0.216/hr compute
compute_options = { vmss = true, ... }           # $0.19/hr — show rehost path
deploy_dns   = true                              # ~$0.90/mo — show delegation + A record (docs/02 §6)
```

When `deploy_firewall = false` the default egress route is automatically
omitted (no blackhole) — egress goes direct, NSGs still enforce.

**Demo script for management (20 min):**

1. Portal tour: hub-spoke VNets, NSGs, route tables (5 min)
2. `terraform plan -var-file=envs/sandbox.tfvars` → show everything as code (5 min)
3. Enable firewall flag → apply → walk the policy rule collections (10 min)
4. **Turn the flag back off and apply** — emphasize: cost is controlled by code

## 6. Budget alert

The bootstrap Terraform can create a subscription-wide **$150 monthly
notification budget** with 80% and 100% actual-spend alerts. It is not an
enforcement mechanism and is not currently provisioned. Before deployment,
verify **Cost Management + Billing → Free services / Your
subscription → Spending limit** shows that the Free Trial spending limit is
active. If the spending limit is off, stop: the $200 credit alone does not
guarantee that no card charges will occur.

## 7. Teardown

No automated cleanup is configured for the current AKS-only run. Keep the
Azure Free Trial spending limit enabled and manually run `terraform destroy`
when the demo is complete. The sandbox resource groups and remote state are
outside the root Terraform state and remain for future runs.

```powershell
cd infra\terraform\root
terraform init -backend-config="resource_group_name=<state-rg>" `
  -backend-config="storage_account_name=<state-account>" `
  -backend-config="container_name=tfstate" `
  -backend-config="key=sandbox/landing-zone.tfstate" `
  -backend-config="use_azuread_auth=true"
terraform destroy -var-file=envs\sandbox.tfvars
```

The OIDC identity and remote state account can be removed with the bootstrap
Terraform after the sandbox state is no longer needed.

## 8. Proof points to capture for management (docs/07)

- Screenshot: `terraform plan` showing the whole platform as code
- Screenshot: pipeline run with all security gates green (docs/05 §1 strip)
- Screenshot: Azure Policy deny firing on a deliberate public-IP attempt
- Screenshot: sandbox policy assignments and a deny-policy evaluation
- Cost report: actual sandbox run-rate vs the on-prem cost table (HLD §2)

## 9. After the trial

- Same code, same modules: change `environment = "dev"` and the tfvars to go
  to a paid subscription — nothing in the design is sandbox-specific.
- Delete sandbox first so nothing free-tier lingers.
- Pipelines: swap `vars.AZURE_*` to the paid subscription's OIDC federated
  credentials (docs/04 §6).
