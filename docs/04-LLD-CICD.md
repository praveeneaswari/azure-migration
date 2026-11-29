# 04 — Low-Level Design: CI/CD Pipelines

**Scope:** repository layout, branching, environments, the five pipelines, secrets, quality
gates, GitOps, rollback. Security gates are listed here; the full tool matrix lives in
[05-Security-by-Design.md](05-Security-by-Design.md).

---

## 1. Repository & branching

```
azure-migration/                  # this repo (platform)
├── infra/terraform/              # landing zone + compute modules
├── infra/bicep/                  # same in Bicep
├── pipelines/                    # pipeline YAML (both platforms)
├── security/                     # security-as-code configs
└── sample-app/                   # reference microservice

apps/<team>/<app>/                # one repo per app team (pattern, not shipped here)
├── src/  Dockerfile  k8s|aca/  tests/
```

| Rule | Setting |
|---|---|
| Model | Trunk-based: short-lived `feature/*` branches, PR to `main` |
| PR requirements | ≥1 reviewer, all gates green (below), no force-push to `main` |
| Versioning | SemVer tags `vX.Y.Z`; container images tagged with **git SHA + digest** (never mutable tags in prod) |
| CODEOWNERS | `infra/**` → platform team; `security/**` → security team; `pipelines/**` → platform + security |

## 2. Environments & promotion

```
PR ──gates──▶ merge to main ──auto──▶ dev ──DAST+tests──▶ manual approval ──▶ uat ──approval──▶ prod
```

| Env | Trigger | Approval | Data |
|---|---|---|---|
| dev | every merge | none | synthetic |
| uat | after dev DAST passes | 1 approver (app owner) | masked copy |
| prod | after uat sign-off | 2 approvers (app owner + platform) | real, backup taken |

Implemented as Azure DevOps **Environments** (approvals/checks) and GitHub **Environments**
(protection rules) — same semantics on both platforms.

## 3. Pipeline inventory

| # | Pipeline | File (AzDO / GitHub) | Trigger | Gates (stop the release if…) |
|---|---|---|---|---|
| P1 | **Terraform platform** | `terraform-infra.yml` / `infra-terraform.yml` | PR + merge to main | fmt, tflint, **Checkov**, **Trivy config**, OPA plan policy, plan review, env approval |
| P2 | **Bicep platform** | `bicep-infra.yml` | PR + merge | `bicep lint`, **Checkov (ARM)**, what-if review, env approval |
| P3 | **App build → release** | `app-build-release.yml` / `app-pipeline.yml` | PR + tag | see §4 |
| P4 | **Nightly security** | (inside P1/P3 schedules) | nightly | rescan images for new CVEs, weekly full DAST, SonarQube nightly |
| P5 | **Non-prod weekend schedule** | `nonprod-schedule.yml` | Fri 12:00 UTC / Mon 00:00 UTC + manual | stop → `az aks stop` + `az vmss deallocate` (dev, uat); start reverses — docs/08 §3 |
| P5 | **Break-glass** | manual runbook | incident | audited, time-boxed, auto-reverts |

## 4. App pipeline (P3) — stage by stage

```mermaid
flowchart LR
    A[Checkout] --> B[Stage: Analyse]
    B --> C[Stage: Build & sign]
    C --> D[Stage: Deploy dev]
    D --> E[Stage: DAST]
    E --> F{Approval}
    F --> G[Stage: Deploy uat]
    G --> H[Stage: Deploy prod]
    H --> I[Stage: Post-deploy verify]
```

| Stage | Steps | Gate |
|---|---|---|
| **Analyse** (parallel) | ① **gitleaks** — secrets ② **SonarQube** — SAST, security hotspots, coverage, quality gate ③ **OWASP Dependency-Check / Trivy fs** — SCA dependencies ④ **Checkov** — IaC in the app repo | Any failure blocks PR |
| **Build & sign** | docker build (BuildKit, non-root) → **Trivy image scan** → **Syft SBOM** → **cosign sign** → push to ACR (OIDC) | CRITICAL/HIGH CVE = fail; unsigned = fail |
| **Deploy dev** | helm/kustomize or `az containerapp create` per `target` input → smoke tests | smoke fail = fail |
| **DAST** | **OWASP ZAP baseline** (+ full scan nightly) against dev URL | ZAP FAIL items = fail |
| **Approval** | Azure DevOps Environment / GitHub Environment | human |
| **Deploy uat/prod** | same deploy, prod waits for uat health window | health check fail = automatic rollback (previous revision/slot/image) |
| **Post-deploy verify** | smoke, synthetic canary, Defender/Policy compliance check, notify | — |

`target` input (`aks` | `aca` | `appservice` | `vmss`) selects the deploy steps — the same
pipeline serves all four compute options (see doc 03 §7).

## 5. Platform pipelines (P1/P2)

**Terraform (P1):**

| Job | Steps |
|---|---|
| validate | `terraform fmt -check`, `terraform validate`, **tflint** |
| security-scan | **Checkov** (`-d infra/terraform`), **Trivy config**, secrets scan |
| plan (PR) | `terraform plan -var-file=<env>` → OPA/Conftest policy tests → plan posted as PR comment + artifact |
| apply (merge) | download reviewed plan artifact → `terraform apply` → env approval (dev auto, uat/prod gated) |

**Bicep (P2):** `bicep lint` + `bicep build` → Checkov on ARM JSON → `az deployment what-if`
posted to PR → gated deploy. Bicep and Terraform deploy the *same* module set; teams pick one
language per environment (documented choice, not both at once on the same resources).

## 6. Secrets & identity

| Secret type | Where it lives | How pipelines get it |
|---|---|---|
| Azure auth for pipelines | **OIDC federated credentials** (no stored secrets) | `azure/login@v2` with client-id/tenant-id/subscription-id from variable group |
| App secrets (DB strings, API keys) | **Key Vault** | pipeline reads at deploy via OIDC + `@Microsoft.KeyVault()` references in app config |
| VPN shared key, TLS keys | Key Vault | Terraform `azurerm_key_vault_secret` data source, sensitive variable |
| SonarQube token, registry creds (if ever) | Variable group / GitHub Secrets, scoped to pipeline | never in code; gitleaks guards against commits |
| Cluster kubeconfig | short-lived `az aks get-credentials` per run | CI identity has `Azure Kubernetes Service Cluster User Role` only |

Rules: no long-lived service-principal secrets anywhere; every pipeline identity is
least-privilege (separate identities per pipeline); gitleaks runs pre-commit **and** in CI.

## 7. GitOps (optional, recommended for AKS)

- Flux add-on on AKS; `apps/` manifests in Git are the desired state.
- Image update automation: bot bumps image digest in Git after ACR push + signature —
  the **same Kyverno signature check** applies, so Git alone can't introduce an unsigned image.
- App Service / ACA / VMSS stay on pipeline deploys (no cluster to GitOps).

## 8. Rollback

| Option | Mechanism | RTO |
|---|---|---|
| Containers (AKS/ACA) | redeploy previous digest / ACA previous revision | minutes |
| App Service | slot swap back | minutes |
| VMSS | previous image version + instance reimage | 10–20 min |
| Infrastructure | `terraform apply` of previous git tag (state keeps history) | 15–60 min |
| Data | backup restore per runbook (doc 06) | per RPO |

Every prod deploy leaves an immutable trail: git SHA → image digest → pipeline run → approval
record — this is the audit evidence for compliance.

## 9. Local developer loop (shift-left)

```bash
pre-commit install          # gitleaks + fmt + lint on every commit
make test                   # unit tests + coverage gate (same as CI)
make scan                   # trivy fs + checkov locally, same configs as CI
terraform fmt/validate      # pre-push hook
```

Same tools, same config files (`security/`), so "works locally" ≈ "passes CI".

Next: security design → [05-Security-by-Design.md](05-Security-by-Design.md).
