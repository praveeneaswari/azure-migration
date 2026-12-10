# SANDBOX — Azure Free-Tier Trial Environment

**Goal:** run a temporary Terraform sandbox using the Free Trial credit
(**USD 200 for 30 days**) and destroy it three hours after deployment. The
Terraform budget is an alert, not a spending cap. Keep the Azure Free Trial
spending limit enabled and verify it in the Portal before applying. This
environment uses Azure's **Malaysia West** region in Kuala Lumpur
(`malaysiawest`, in the Southeast Asia geography), `envs/sandbox.tfvars`, and
the reserved address ranges from docs/02 §2: hub `172.22.0.0/16`, spoke
`172.23.0.0/16`, pods `172.24.0.0/16`.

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
| Container Apps (scale-to-zero, one replica max) | Consumption-based | Public app endpoint with platform-managed TLS |
| Log Analytics / App Insights | Ingestion and retention may incur charges | Monitoring |
| API Management Consumption | Per-call billing | No minimum instance |
| Terraform state storage | Small, persistent storage charge | Kept for subsequent runs |

These are estimates, not a guarantee or a complete quote; Azure pricing lookup
did not return regional SKU prices during setup. The $150 monthly budget in
Terraform sends 80%/100% notifications and **does not stop deployment or
charges**. The workflow schedules Terraform destroy three hours after the
deployment job completes; an independent five-minute scheduled workflow also
checks the expiry stored in Terraform state and destroys an expired sandbox.
The Free Trial spending limit is the only billing-level cap; verify that it is
active before applying.

The GitHub repository variables are configured, but this private repository's
current GitHub plan does not support required Environment reviewers or main
branch protection. Do not publish or run the privileged deployment/cleanup
workflows until those protections are available. The expiry timestamp alone
does not delete Azure resources. For local Terraform applies, manually run the
destroy plan before the reported expiry.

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
digest-pinned image on `main` using GitHub OIDC. It uses `az aks command invoke`
to reach the private API without adding a billed runner; Microsoft documents
this command-invoke path as unsuitable for production automation. For a
long-lived deployment pipeline, move the runner into the VNet. The app is
published as a `ClusterIP` service only; public ingress is not configured.
The workflow uses the existing `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, and
`AZURE_SUBSCRIPTION_ID` repository variables and the `sandbox` GitHub
Environment. Terraform grants its OIDC principal `AcrPush`; AKS nodes use
their managed identity to pull the image.

## 3. Optional resources (OFF by default)

| Piece | Run-rate | Sandbox hourly cost |
|---|---|---|
| Azure Firewall Standard | ~$840/mo | **~$1.15/hr** |
| S2S VPN Gateway VpnGw1 | ~$137/mo | **~$0.19/hr** |
| Application Gateway WAF_v2 | ~$150–200/mo estimate | Not deployed in the sandbox |
| Public DNS zone | ~$0.90/mo | **~$0.0013/hr** |
| VMSS (2× D2s_v5) | ~$50/mo | **~$0.19/hr** |

The sandbox defaults leave Application Gateway, DNS, Firewall, VPN, and VMSS
disabled. AKS and Container Apps are enabled for this demo. Container Apps is
externally reachable through its Azure-managed HTTPS hostname; the workflow
verifies the certificate normally without disabling TLS validation.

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

Copy the bootstrap outputs into GitHub repository **Variables**:
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
`TF_STATE_RESOURCE_GROUP`, and `TF_STATE_STORAGE_ACCOUNT` (already configured
for this repository). For a private repository, GitHub Pro or a supporting
organization plan is required to restrict deployments to `main` and add a
required reviewer to `sandbox`. Configure `sandbox-plan`, `sandbox`, and
`sandbox-destroy` only after those protections are available; do not substitute
an unprotected environment.
The OIDC identity has Contributor and Role Based Access Control Administrator
on the four sandbox resource groups, Resource Policy Contributor only on the
sandbox spoke group, and Storage Blob Data Contributor on the state account.
It has no subscription-wide deployment role. The budget and custom policy
definitions are provisioned by the interactive bootstrap principal.

The sandbox uses Container Apps for the sample app. App Service B1 could not be
allocated in Malaysia West, so App Service is disabled for this deployment.
With an empty `container_image`, Terraform deploys the public Container Apps
quickstart image on port 80. The workflow builds the repository's sample app,
pushes it to ACR, and switches the Container App to port 8080 with `/healthz`
probes; it then enables the Consumption APIM API against that app. ACR Tasks
are not available in Malaysia West, so the image build runs on the GitHub
hosted runner and pushes directly to ACR.

Run **Actions → Sandbox infrastructure and app → Run workflow** on `main`.
The default is plan-only. To deploy, start a run with `confirm_changes=true`,
review its plan, then approve the `sandbox` environment gate. The workflow
applies that saved plan, builds/pushes the sample app, and verifies `/healthz`.
Terraform state is stored remotely with Azure AD/OIDC auth.

The bootstrap and sandbox infrastructure have been applied and stored in the
remote backend. The live Container Apps endpoint currently serves the public
quickstart image; `terraform output -raw public_url` returns its URL. GitHub
Actions has the repository variables but still requires protected Environments
and published workflows before CI/CD and scheduled cleanup can run. Until then, check
`terraform output -raw sandbox_expires_at` and run the Terraform destroy
workflow or `terraform destroy` before that time.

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

## 6. Budget alert (Terraform)

Terraform creates a subscription-wide **$150 monthly notification budget**
with 80% and 100% actual-spend alerts. It is not an enforcement mechanism.
Before deployment, verify **Cost Management + Billing → Free services / Your
subscription → Spending limit** shows that the Free Trial spending limit is
active. If the spending limit is off, stop: the $200 credit alone does not
guarantee that no card charges will occur.

## 7. Teardown

The GitHub workflow destroys the sandbox workload three hours after the
deployment job finishes. An independent scheduled cleanup workflow checks the
Terraform expiry every five minutes and destroys the workload if the original
run was cancelled. This is still best-effort automation; keep the Azure Free
Trial spending limit enabled. The bootstrap-managed resource groups, policy
definitions, budget, identity, and remote state remain; they are needed for
future runs and the groups themselves have no hourly resource charge. To
destroy the workload sooner, run the same workflow with
`operation=destroy` and `confirm_changes=true`.

```powershell
cd infra\terraform\root
terraform init -backend-config="resource_group_name=<state-rg>" `
  -backend-config="storage_account_name=<state-account>" `
  -backend-config="container_name=tfstate" `
  -backend-config="key=sandbox/landing-zone.tfstate" `
  -backend-config="use_azuread_auth=true"
terraform destroy -var-file=envs\sandbox.tfvars
```

The OIDC identity and remote state account are intentionally retained by
teardown so the workflow remains reusable; they have ongoing role assignments
and a small storage cost. Remove them with the bootstrap Terraform only after
the sandbox state is no longer needed.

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
