# On-Premises to Azure Migration — Architecture & Engineering Package

Deliverables for moving line-of-business applications from on-premises datacentres to Azure,
including network/firewall design, four candidate compute platforms, IaC (Terraform **and**
Bicep), CI/CD pipelines (Azure DevOps **and** GitHub Actions) and **security embedded at every
stage** (SonarQube, SAST, SCA, container scanning, image signing, DAST, WAF, Defender, Sentinel).

> Sample organisation name is **"Northwind Retail"** (`nw-` prefix) and sample regions are
> `southeastasia` / `eastasia`. Rename everywhere before use. CIDR ranges assume on-premises
> uses `10.0.0.0/8` and `192.168.0.0/16` — **verify against your real address plan**; Azure
> ranges here are deliberately carved from `172.16.0.0/12` to avoid overlap.

## Documents (start here)

| # | Document | Audience | Purpose |
|---|---|---|---|
| 1 | [docs/01-HLD.md](docs/01-HLD.md) | Management + architects | High-level design: business case, target state, migration strategy, **4-option compute comparison**, security posture, cost/timeline/risks |
| 2 | [docs/02-LLD-Network-Firewall.md](docs/02-LLD-Network-Firewall.md) | Engineers | Low-level network: address plan, subnets, NSGs, Azure Firewall policies, hybrid VPN→ExpressRoute, DNS, ingress/egress flows |
| 3 | [docs/03-LLD-Compute-Options.md](docs/03-LLD-Compute-Options.md) | Management + engineers | All four compute options (AKS / Container Apps / App Service / VM rehost) in depth with a decision matrix — **management picks one** |
| 4 | [docs/04-LLD-CICD.md](docs/04-LLD-CICD.md) | Engineers | Pipelines, branching, environments, approvals, GitOps, where each pipeline sits |
| 5 | [docs/05-Security-by-Design.md](docs/05-Security-by-Design.md) | Security + engineers | **Security at every stage**: tool placement matrix (SonarQube/SAST/SCA/scanning/signing/DAST/WAF/Defender/Sentinel), threat model, vuln SLAs |
| 6 | [docs/06-Migration-Runbook.md](docs/06-Migration-Runbook.md) | Delivery team | Discovery, assessment, waves, cutover, rollback, hypercare, RACI |
| 7 | [docs/07-Management-Deck.md](docs/07-Management-Deck.md) | Management | Slide-by-slide presentation outline with talking points |
| 8 | [docs/08-Cost-Governance.md](docs/08-Cost-Governance.md) | Management + platform | **Cost audit of this package**: trims applied (−87% non-prod run-rate), weekend start/stop design, standing cost controls |
| 9 | [docs/09-Agent-Rollout.md](docs/09-Agent-Rollout.md) | Platform + management | **Autonomous rollout** — can an AI agent deploy this from git with no manual fiddling? Verdict, runbook, safety rails |
| 10 | [docs/10-LLD-API-Management.md](docs/10-LLD-API-Management.md) | Engineers | **API gateway (AWS API Gateway parity)** — APIM feature mapping, tiers/cost, policy, backend allow-path, smoke test |

## Code

| Path | What | Notes |
|---|---|---|
| `infra/terraform/` | Terraform for the full landing zone + all 4 compute options | `root/main.tf` wires modules behind `compute_options` flags so only chosen options deploy; `deploy_appgw` / `deploy_dns` / `deploy_agic` gate the public frontend (docs/02 §6–§7) |
| `infra/bicep/` | Bicep equivalent of the Terraform above | Same flags via `deployAks` / `deployContainerApps` / `deployAppService` / `deployVmss` / `deployAppgw` / `deployDns` / `deployAgic` params |
| `pipelines/azure-devops/` | Azure DevOps YAML: Terraform, Bicep, app build→release | Includes SAST/SCA/image-scan/DAST stages with quality gates |
| `pipelines/github-actions/` | GitHub Actions equivalents | OIDC federation to Azure, same security gates + **P5 weekend start/stop** |
| `automation/` | Scheduled ops scripts | `nonprod-start-stop.ps1` — deallocates dev/uat AKS + VMSS on Fri, starts Mon (docs/08 §3) |
| `security/` | Security-as-code configs | gitleaks, SonarQube project, Trivy policy, Kyverno admission policies, OPA/Conftest plan policies |
| `sample-app/` | Reference microservice (Python) | Used by the pipelines: Dockerfile, K8s manifests, ACA manifest |

## The four compute options (management decision required)

All four are implemented in both IaC languages and all pipelines can target any of them:

1. **AKS** — full Kubernetes control, fits complex microservice estates
2. **Azure Container Apps** — serverless containers, less ops overhead
3. **App Service (containers)** — simplest PaaS, least control
4. **VM rehost (VMSS)** — lift-and-shift first, containerise later

See [docs/03-LLD-Compute-Options.md](docs/03-LLD-Compute-Options.md) for the decision matrix.
The recommended default for the business case is a **phased path**: rehost → containerise →
orchestrate, starting with whichever option the matrix scores highest for wave 1.

## Security gates in one line per stage

```
commit ── gitleaks ──▶ PR ── SonarQube + SAST + SCA + Checkov ──▶ build ── Trivy + SBOM + cosign ──▶
deploy(dev) ── Kyverno admission ──▶ DAST (OWASP ZAP vs staging) ──▶ approval ──▶ deploy(prod) ──▶
runtime ── WAF + Defender + Sentinel + IDPS ──▶ continuous ── nightly rescan + policy compliance
```

Full matrix: [docs/05-Security-by-Design.md](docs/05-Security-by-Design.md).

## Prerequisites

- Terraform >= 1.9, azurerm provider `~> 4.0` (validated against 4.70+ docs)
- Bicep >= 0.36 (CLI) or VS Code Bicep extension
- Azure CLI >= 2.60 for local deploys; pipelines use OIDC (no long-lived secrets)
- SonarQube server or SonarCloud project (URL + token as pipeline variables)
- An Azure subscription set up per environment (dev / uat / prod)

## Quick start

```bash
# 1. Terraform — pick an environment
cd infra/terraform/root
terraform init
terraform plan -var-file=dev.tfvars        # review
terraform apply -var-file=dev.tfvars

# 2. Bicep — same result
cd infra/bicep
az deployment sub create -l southeastasia -f main.bicep -p envs/dev.bicepparam

# 3. Pipelines — import the YAML under pipelines/ into Azure DevOps / GitHub,
#    set variable groups (see docs/04-LLD-CICD.md §Secrets), activate.
```
