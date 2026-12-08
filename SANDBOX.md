# SANDBOX — Azure Free-Tier Trial Environment

**Goal:** run a real, working slice of the landing zone inside Azure's free
credit (**USD 200 for 30 days**, plus always-free services) without the
expensive platform pieces burning it. Everything here uses the `sandbox`
environment (`envs/sandbox.tfvars` / `envs/sandbox.bicepparam`) with the
reserved address ranges from docs/02 §2: hub `172.22.0.0/16`, spoke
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

## 2. What runs always-on in sandbox (≈ USD 20–25 / month)

| Component | Cost | Why it stays on |
|---|---|---|
| RGs, VNets, subnets, NSGs, route tables, peering | **free** | fabric |
| Key Vault, Policy assignments, Defender free tier | **free / near-free** | security baseline |
| Log Analytics (first 5 GB/mo) | **free** | logging |
| Azure Container Apps (scale-to-zero) | **~$1–3** | compute option B demo |
| App Service **B1v3** | **~$13** | compute option C demo |
| ACR Standard | **~$5** | image registry |
| App Insights, alerts | **free tier** | monitoring |
| API Management (Consumption) | **~$0 idle** | API gateway demo (docs/10) — per-call billing only |

> dev/uat run the same cost discipline on a schedule: P5 stops their AKS/VMSS
> every Friday 20:00 SGT and starts it Monday 08:00 SGT — full audit and
> savings in [docs/08-Cost-Governance.md](docs/08-Cost-Governance.md).

## 3. What is OFF by default (demo toggles — SANDBOX.md §5)

| Piece | Run-rate | Sandbox hourly cost |
|---|---|---|
| Azure Firewall Standard | ~$840/mo | **~$1.15/hr** |
| S2S VPN Gateway VpnGw1 | ~$137/mo | **~$0.19/hr** |
| Application Gateway WAF_v2 | ~$150–200/mo | **~$0.21–0.28/hr** (plus its static public IP) |
| Public DNS zone | ~$0.90/mo | **~$0.0013/hr** — flip on with the gateway to demo delegation |
| AKS (2× D2s_v5) | ~$70/mo | **~$0.19/hr** |
| VMSS (2× D2s_v5) | ~$50/mo | **~$0.19/hr** |

`deploy_appgw = false` **and** `deploy_dns = false` in `sandbox.tfvars` /
`sandbox.bicepparam` — that is what keeps the standing total at **$0**.

Rule of thumb: keep each demo under 4 hours ≈ **< $5 per piece**. $200 credit
covers the always-on slice plus ~15 short demos of everything.

## 4. Deploy (after az login)

**Terraform:**

```powershell
cd infra\terraform\root
terraform init
terraform plan  -var-file=envs\sandbox.tfvars
terraform apply -var-file=envs\sandbox.tfvars
```

**Bicep (same result, pick one per deployment):**

```powershell
az deployment sub create -l southeastasia -n lz-sandbox `
  -f infra\bicep\main.bicep -p infra\bicep\envs\sandbox.bicepparam
```

Expected first apply: ~10–15 min (no firewall/VPN). Outputs: VNet IDs, Key
Vault URI, ACR login server, App Service hostname, ACA environment ID.

## 5. Demo toggles (enable → show → turn OFF again)

Edit `sandbox.tfvars` (or `sandbox.bicepparam`) — flip the flag, apply, demo,
flip back, apply (this destroys the demo resource):

```hcl
deploy_firewall     = true   # $1.15/hr — show Firewall policy, IDPS, UDR egress
deploy_connectivity = true   # $0.19/hr — show VPN gateway (30–45 min to create!)
compute_options = { aks = true, ... }            # $0.19/hr — show Kyverno + AGIC
compute_options = { vmss = true, ... }           # $0.19/hr — show rehost path
deploy_appgw = true                              # ~$0.25/hr — show WAF_v2 + 80→443 + /healthz
deploy_dns   = true                              # ~$0.90/mo — show delegation + A record (docs/02 §6)
```

When `deploy_firewall = false` the default egress route is automatically
omitted (no blackhole) — egress goes direct, NSGs still enforce.

**Demo script for management (20 min):**

1. Portal tour: hub-spoke VNets, NSGs, route tables (5 min)
2. `terraform plan -var-file=envs/sandbox.tfvars` → show everything as code (5 min)
3. Enable firewall flag → apply → walk the policy rule collections (10 min)
4. **Turn the flag back off and apply** — emphasize: cost is controlled by code

## 6. Budget alert (do this first — your safety net)

```powershell
az budget create --name sandbox-budget --amount 150 --time-grain Monthly `
  --category Cost --start-date 2026-12-01 --end-date 2026-12-31 `
  --notifications '[{"alertEnabled":true,"threshold":80,"operator":"GreaterThan","category":"Cost"}]'
```

Portal alternative: **Cost Management + Billing → Budgets → Add** — set $150
with 80%/100% email alerts. Free credit runs out in 30 days anyway; the
budget stops surprises if the card converts to pay-as-you-go.

## 7. Full teardown (end of trial)

```powershell
cd infra\terraform\root
terraform destroy -var-file=envs\sandbox.tfvars
# Bicep equivalent:
az deployment sub delete -n lz-sandbox
# Then delete any leftover resource groups:
az group list --query "[?tags.managedby!=''][].name" -o tsv | ForEach-Object { az group delete -n $_ --yes }
```

Everything is tagged `managedby=terraform|bicep`, `costcenter=sandbox-free-tier`
— that's how you find (and delete) it all.

## 8. Proof points to capture for management (docs/07)

- Screenshot: `terraform plan` showing the whole platform as code
- Screenshot: pipeline run with all security gates green (docs/05 §1 strip)
- Screenshot: Azure Policy deny firing on a deliberate public-IP attempt
- Screenshot: Defender recommendation + Secure Score
- Cost report: actual sandbox run-rate vs the on-prem cost table (HLD §2)

## 9. After the trial

- Same code, same modules: change `environment = "dev"` and the tfvars to go
  to a paid subscription — nothing in the design is sandbox-specific.
- Delete sandbox first so nothing free-tier lingers.
- Pipelines: swap `vars.AZURE_*` to the paid subscription's OIDC federated
  credentials (docs/04 §6).
