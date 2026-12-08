# 08 — Cost Governance & Non-Prod Cost Audit

**Audience:** management + platform team · **Companion to:** docs/07 (deck),
docs/04 §3 (P5 pipeline), SANDBOX.md (free-tier trial)

**Verdict of this audit:** the package originally shipped *design-complete*
everywhere — every expensive platform piece on, in every non-prod environment,
24×7. That is correct for prod and wrong for dev/uat. The trims below cut the
non-prod run-rate from **≈ USD 2,500/mo to ≈ USD 335/mo (~87%)** without
removing anything from the design: every piece stays one IaC flag away.

---

## 1. What was audited

| Area | Files reviewed | Result |
|---|---|---|
| Per-env defaults (compute, SKUs, flags) | `envs/{dev,uat,prod,sandbox}.tfvars` + `.bicepparam` | **3 findings — fixed** (§2) |
| Always-on platform services (firewall, VPN, bastion, gates) | root `main.tf` / `main.bicep` modules | **2 findings — fixed in dev/uat** |
| Paid security add-ons | `defender_plans` defaults | **1 finding — fixed in dev** |
| Hours-of-operation (nights/weekends) | — | **gap — filled by P5 schedule** (§3) |
| Logging / monitoring run-rate | `modules/monitoring` | OK — first 5 GB/mo free, retention documented (§5) |
| Container compute | `modules/containerapps` | OK — scale-to-zero by design |
| Sandbox (free-tier trial) | `sandbox.tfvars`, SANDBOX.md | OK — already trimmed in the sandbox pass |
| Prod | `prod.tfvars` | Untouched — firewall Premium, VpnGw2, all compute on are deliberate (docs/02, docs/03) |

## 2. Findings and trims applied

| # | Finding | Before | After | Saving |
|---|---|---|---|---|
| 1 | Azure Firewall Standard running in **dev and uat** continuously | `deploy_firewall = true` (default) | `false` in dev + uat (Terraform **and** Bicep) | **~$840/mo × 2 envs** |
| 2 | S2S VPN gateway VpnGw1 running in **dev and uat** continuously | `deploy_connectivity = true` (default) | `false` in dev + uat | **~$137/mo × 2 envs** |
| 3 | VMSS rehost stack deployed in dev although the decision is deferred | `compute_options.vmss = true` | `false` in dev (uat keeps it for rehost validation) | ~$50/mo + disk |
| 4 | All 10 paid Defender plans billed in dev | `defender_plans` default all `true` | dev = free **Cloud Posture only** (Secure Score + policy stay on); uat/prod keep every plan | est. ~$30–60/mo |
| 5 | Non-prod compute burning all weekend | no schedule | **P5 weekend schedule** — stop Fri 20:00 SGT, start Mon 08:00 SGT (§3) | AKS/VMSS × 2 days/week |
| 6 | Public frontend added **post-audit** (App Gateway WAF_v2 + public DNS zone, docs/02 §6/§7) | — | `deploy_appgw = false` in **dev/uat/sandbox** (`deploy_dns = false` in sandbox too); ON only in prod | WAF_v2 **~$150–200/mo** and zone **~$0.90/mo** are never standing cost outside prod |

**Deliberately NOT changed (justified cost):**

| Item | Why it stays |
|---|---|
| uat `P1v3` App Service plan | SKU parity with prod — otherwise uat silently tests a different platform |
| uat firewall **during RC test windows** | firewall policy must be validated before prod; flag it on for the window, off after |
| Defender plans in uat + prod | security validation is the point of uat (docs/05) |
| prod everything | prod runs 24×7 by definition |
| Log Analytics / App Insights | within the free 5 GB/mo at this scale |
| ACA in all envs | scales to zero — costs ~$1–3/mo only |
| APIM (added post-audit) | **Consumption tier = $0 idle** (per-call billing) in dev/uat/sandbox; prod runs Standard deliberately (SLA + static egress IPs) — see docs/10 §4 |
| App Gateway WAF_v2 in **prod** (added post-audit) | it *is* the customer-facing edge (docs/02 §7) — ~$150–200/mo standing, budgeted as prod run-rate. Dev/uat/sandbox pay nothing: `deploy_appgw = false`. Public DNS zone **$0.90/mo** stays on in dev/uat (delegation testable), off in sandbox |

**How to enable a piece briefly (dev/uat):** flip the flag in **both**
`envs/<env>.tfvars` and `envs/<env>.bicepparam` (keep the two IaC tracks in
parity), apply, demo/test, flip back, apply. Same pattern as SANDBOX.md §5.

## 3. Weekend / after-hours shutdown (non-prod)

### What runs the shutdown

| Piece | Mechanism | Job |
|---|---|---|
| **AKS** (dev, uat) | `az aks stop` / `az aks start` — deallocates control plane + nodes, state preserved 12 months | P5 |
| **VMSS + standalone VMs** | `az vmss deallocate` / `az vmss start` (stopped ≠ deallocated — we deallocate, so billing stops) | P5 |
| **Container Apps** | nothing — already scale-to-zero | — |
| **App Service plan** | **cannot be stopped** — the plan bills even with all apps stopped (only Free-SKU downscale, plan deletion, or the plan SKU itself stops billing) | reported by the script; keep `B1v3` (~$13) or set `compute_options.appservice = false` |
| **Azure Firewall / VPN gateway** | **cannot be stopped** while provisioned — billing is hourly from provisioning | already off in dev/uat (§2); toggle flags for windows |
| **Application Gateway WAF_v2 / public DNS zone** | **cannot be stopped** — WAF_v2 bills hourly from provisioning (~$150–200/mo), zone bills monthly (~$0.90) | already off outside prod (§2); `deploy_appgw` / `deploy_dns` flags for demo windows |
| **Bastion / public IPs / Gateways** | billed while provisioned | not deployed by default in non-prod |

### How it runs

- **Script:** `automation/nonprod-start-stop.ps1` — PowerShell, runs on your
  Windows box *and* on the GitHub runner (`pwsh`). Supports `-WhatIf`.
  It hard-rejects `prod`.
- **Schedule:** `pipelines/github-actions/nonprod-schedule.yml` (**P5**), OIDC
  login (no secrets):
  - `cron: 0 12 * * 5` → Friday 12:00 UTC = **Fri 20:00 SGT — Stop**
  - `cron: 0 0 * * 1` → Monday 00:00 UTC = **Mon 08:00 SGT — Start**
  - `workflow_dispatch` → run either action on demand, per environment
- Manual run:

```powershell
./automation/nonprod-start-stop.ps1 -Action Stop   -Environments dev,uat -WhatIf
./automation/nonprod-start-stop.ps1 -Action Start  -Environments dev
```

> **Note:** GitHub disables `schedule:` workflows after **60 days without repo
> activity** — a trivial commit (or a Dependabot PR) keeps it alive. If you
> prefer a first-party scheduler, the identical script plugs into an Azure
> Automation runbook or Logic App on the same cron (docs/09 §5 lists the
> trade-offs).

### Expected saving (P5 + §2 trims, per month)

| Env | Before (24×7) | After |
|---|---|---|
| dev | ~$1,160 | **~$65** (AKS $70×5/7 + B1v3 $13 + ACA $3 + ACR $5) |
| uat | ~$1,350 | **~$270** (AKS/VMSS on weekdays only + P1v3 $70 + ACA/ACR + Defender) |
| **total non-prod** | **~$2,510** | **~$335 (−87%)** |

## 4. Standing cost controls (already in the package)

1. **Budgets** — SANDBOX.md §6 pattern (`az budget create`, 80%/100% alerts);
   repeat per subscription: dev $150, uat $300, prod per forecast.
2. **Everything as code** — no portal-created resources, no snowflake spend:
   `terraform plan` diff = cost diff; the OPA gate (security/conftest) blocks
   plans missing required tags, so costcenter tagging can't drift.
3. **Tag enforcement** — `environment`, `costcenter`, `owner` are OPA-required
   tags; Cost Management → Cost Analysis filters straight off them.
4. **SKU guardrails** — small non-prod SKUs live in tfvars (D2s_v5 in dev),
   `firewall_sku`/`vpn_gw_sku` validated, prod sizes only in prod.tfvars.
5. **Defender review** — paid plans are per-resource billing; review quarterly
   against actual asset counts.

## 5. Recommendations not applied (next optimizations)

| Idea | Saving | Effort |
|---|---|---|
| **Shared non-prod hub** — one firewall + one VPN gateway serving dev+uat instead of one each | ~$980/mo | medium (address-plan rework, docs/02) |
| **Azure Automation runbook** instead of GitHub cron for start/stop | same | removes the 60-day schedule caveat; needs an Automation account |
| **Reserved instances / savings plans** for prod after 3 months of steady state | ~30–40% on prod compute | low, once sizing is proven |
| **AKS autoscaler + Karpenter-style node provisioning** | uat node idle time | medium |
| **ACR purge policy / georeplication trim** | ~$2–3/mo | low |
| **Log Analytics retention + daily cap** | guards against ingestion spikes | low (monitoring module already sets retention) |
| **App Service downscale at night via deployment slots** | ~$13/mo | poor trade — loses the always-on demo; not recommended |

## 6. Proof points for management (add to docs/07 slide 7)

- Cost analysis filtered on `costcenter=platform-dev` **before vs after** this
  audit (screenshot the run-rate drop).
- P5 pipeline run log: Friday stop → resources `deallocated`, Monday start.
- `terraform plan` with `deploy_firewall = false` → plan shows firewall
  destroy only; nothing else changes (cost is controlled by code).
- Budget alert email from the 80% threshold.
