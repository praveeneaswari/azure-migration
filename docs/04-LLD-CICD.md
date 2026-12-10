# 04 — Low-Level Design: CI/CD Pipelines

**Scope:** repository layout, branching, environments, pipelines, secrets, quality
gates, GitOps, rollback. Security gates are listed here; the full tool matrix lives in
[05-Security-by-Design.md](05-Security-by-Design.md).

---

## 1. Repository & branching

```
azure-migration/                  # this repo (platform)
├── infra/terraform/              # landing zone + compute modules
├── pipelines/                    # pipeline YAML (both platforms)
├── .github/workflows/            # GitHub Actions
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
| P2 | **App build → release** | `app-build-release.yml` / `app-pipeline.yml` | PR + tag | see §4 |
| P3 | **Nightly security** | (inside P1/P2 schedules) | nightly | rescan images for new CVEs, weekly full DAST, SonarQube nightly |
| P4 | **Non-prod weekend schedule** | `pipelines/github-actions/nonprod-schedule.yml` | Fri 12:00 UTC / Mon 00:00 UTC + manual | stop → `az aks stop` + `az vmss deallocate` (dev, uat); start reverses — docs/08 §3 |
| P5 | **Sandbox AKS CI/CD** | `.github/workflows/aks-cicd.yml` | PR + push to main + manual | unit tests, Trivy image scan, OIDC ACR push, digest-pinned private-cluster rollout |
| P6 | **Break-glass** | manual runbook | incident | audited, time-boxed, auto-reverts |

## 4. App pipeline (P2) — stage by stage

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
| **Deploy uat/prod** | same deploy; uat runs a **health gate** (fail = run red, nothing promoted), prod adds a health window | prod health check fail = **automatic rollback** (previous revision/slot/image — §8) |
| **Post-deploy verify** | smoke, synthetic canary, Defender/Policy compliance check, notify | — |

`target` input (`aks` | `aca` | `appservice` | `vmss`) selects the deploy steps — the same
pipeline serves all four compute options (see doc 03 §7).

## 5. Platform pipeline (P1)

**Terraform (P1):**

| Job | Steps |
|---|---|
| validate | `terraform fmt -check`, `terraform validate`, **tflint** |
| security-scan | **Checkov** (`-d infra/terraform`), **Trivy config**, secrets scan |
| plan (PR) | `terraform plan -var-file=<env>` → OPA/Conftest policy tests → plan posted as PR comment + artifact |
| apply (merge) | download reviewed plan artifact → `terraform apply` → env approval (dev auto, uat/prod gated) |

## 6. Secrets & identity

| Secret type | Where it lives | How pipelines get it |
|---|---|---|
| Azure auth for pipelines | **OIDC federated credentials** (no stored secrets) | `azure/login@v2` with client-id/tenant-id/subscription-id from variable group |
| App secrets (DB strings, API keys) | **Key Vault** | pipeline reads at deploy via OIDC + `@Microsoft.KeyVault()` references in app config |
| VPN shared key, TLS keys | Key Vault | Terraform `azurerm_key_vault_secret` data source, sensitive variable |
| SonarQube token, registry creds (if ever) | Variable group / GitHub Secrets, scoped to pipeline | never in code; gitleaks guards against commits |
| Cluster deployment access | short-lived kubeconfig for VNet-reachable clusters; sandbox uses `az aks command invoke` | sandbox uses the existing OIDC identity and its resource-group `Contributor` permission; use an in-VNet runner for long-lived production automation |

Rules: no long-lived service-principal secrets anywhere; scope each pipeline
identity to its workload and environment, and prefer separate identities per
pipeline. The temporary sandbox exception and its constrained role delegation
are documented below. Gitleaks runs pre-commit **and** in CI.

### 6.1 Temporary Terraform sandbox

The active workflow at `.github/workflows/sandbox.yml` is a manual, `main`-only
Terraform deployment for the Free Trial sandbox. It creates a saved plan first;
`confirm_changes=true` applies that exact reviewed plan after the `sandbox`
environment approval, builds the sample app, updates Container Apps to the
commit image (App Service is disabled in this sandbox because Malaysia West
has no available B1 capacity), and checks `/healthz` over
trusted HTTPS from the Container Apps platform hostname. A separate job
destroys the sandbox after three hours, with an independent scheduled cleanup
as a fallback if the deployment run is cancelled. Immediate destroy is also
available through `operation=destroy`.

The separate `.github/workflows/aks-cicd.yml` tests and scans the sample app
on pull requests, then builds, pushes, and deploys a digest-pinned image on
`main`. It reaches the private AKS API through `az aks command invoke` and
exposes only a cluster-internal `ClusterIP` service. Microsoft documents
command invoke as unsuitable for production automation; use a runner inside
the VNet for a long-lived pipeline. This sandbox pipeline shares the existing
Terraform OIDC identity, whose Contributor and RBAC Administrator roles are
scoped to the sandbox resource groups. The RBAC Administrator assignments use
Azure ABAC conditions to allow only role definitions used by this Terraform
stack, and to allow the RBAC Administrator role only when assigned back to the
same GitHub service principal.

Bootstrap the GitHub OIDC identity and Azure Storage state account with
`infra/terraform/github-oidc`. The workflow requires repository variables
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
`TF_STATE_RESOURCE_GROUP`, and `TF_STATE_STORAGE_ACCOUNT`. Configure GitHub
Environments `sandbox-plan` (main-only, no reviewer), `sandbox` (main-only,
required reviewer), and `sandbox-destroy` (main-only, no reviewer gate). Keep
the bootstrap state account and OIDC identity until no Terraform state needs
them.

The interactive bootstrap principal creates the sandbox resource groups,
subscription budget, and custom policy definitions, then grants the GitHub OIDC
identity permissions only on the four sandbox resource groups and remote-state
storage. The workflow identity has Contributor and Role Based Access Control
Administrator on those resource groups, plus Resource Policy Contributor only
on the spoke group; the administrator role is constrained by an Azure ABAC
condition and cannot be delegated to other principals. It has no
subscription-wide deployment role. Protect
`main`, review workflow changes, and use the identity only for the sandbox.
The Terraform $150 budget sends notifications only—it is not a spending cap.
Keep the Azure Free Trial spending limit enabled and verify it before applying.

## 7. GitOps (optional, recommended for AKS)

- Flux add-on on AKS; `apps/` manifests in Git are the desired state.
- Image update automation: bot bumps image digest in Git after ACR push + signature —
  the **same Kyverno signature check** applies, so Git alone can't introduce an unsigned image.
- App Service / ACA / VMSS stay on pipeline deploys (no cluster to GitOps).

## 8. Rollback

There are three rollback planes: **app release** (automatic, in-pipeline),
**platform/IaC** (re-apply previous SHA), and **cutover data** (docs/06 §4).
Every prod deploy leaves an immutable trail: git SHA → image digest → pipeline run →
approval record — the run log doubles as the audit evidence.

### 8.1 App release — automatic in P2

The prod stage of `app-pipeline.yml` / `app-build-release.yml` runs
**capture → deploy → health window (12 × 10 s `/healthz`) → auto-rollback**, per `target`:

| target | rollback target (captured first) | deploy | auto-rollback on health-gate fail |
|---|---|---|---|
| `aks` | current pod image | manifest apply + `rollout status` | `kubectl rollout undo deploy/sample-app` |
| `aca` | newest **active** revision | `az containerapp update` (Multi-rev mode → new revision) + pin `latest=100` | activate previous revision, pin `PREV=100`, deactivate the failed revision |
| `appservice` | staging-slot swap pair | container config on **staging slot** → `slot swap` | swap back (swap is symmetric) |
| `vmss` | `imageReference.version` | `update-instances` (reimage from model) | restore previous image version + `az vmss reimage` |

Rules the implementation follows:

- **Never build into the live slot** — App Service always deploys staging → swap,
  so "slot swap back" (below) is always possible, in every environment.
- Deploy command itself failing → step exits red, **no rollback needed** (nothing
  changed). Health gate failing after a successful deploy → rollback runs, then the
  step exits red: a failed release with a recorded rollback is the audit trail.
- **uat** runs the same deploy + health check but *fails the run* instead of
  rolling back (nothing is promoted, no approvers waiting); **dev** is free-fire.
  Prod is the only plane with auto-rollback — the one with approvals on it.

Manual rollback (outside a pipeline, e.g. drift found after a green run):

```bash
aks:        kubectl rollout undo deploy/sample-app -n app
aca:        az containerapp revision activate -g <rg> -n ca-<env>-app --revision <prev>
            az containerapp ingress traffic set -g <rg> -n ca-<env>-app --revision-weight <prev>=100
appservice: az webapp deployment slot swap -g <rg> -n app-<env>-web --slot staging   # again
vmss:       az vmss update -g <rg> -n vmss-<env>-app --set virtualMachineProfile.storageProfile.imageReference.version=<prev>
            az vmss reimage -g <rg> -n vmss-<env>-app --instance-ids "*"
```

### 8.2 Platform / IaC (P1) — re-apply the previous git SHA

Terraform state holds the *current* world, so applying an older SHA makes the
plan compute the reverse diff — rollback is an ordinary reviewed change:

- **GitHub:** Actions → P1 → *Run workflow* → *Use workflow from* = previous tag/SHA
  (then the same plan review + env approval as any apply).
- **Azure DevOps:** queue `terraform-infra.yml` with
  *Specific commit*; the reviewed plan artifact from the original run is retained
  for diff comparison.
- Never edit state by hand; never `terraform destroy` to "roll back".

### 8.3 APIM config (docs/10)

Policies, APIs and named values are 100% IaC → same previous-SHA re-apply via P1.
Ad-hoc portal edits (break-glass) are reverted with the portal's
**API → Revisions → Revert to this revision**, or simply re-apply the last SHA.

### 8.4 Data / cutover

Backup restore, reverse replication or DNS/LB switch back to on-prem per
[06-Migration-Runbook.md §4](06-Migration-Runbook.md) — triggers and the
no-debate declaration rule are pre-agreed and rehearsed before every wave.

| Option | Mechanism | RTO |
|---|---|---|
| Containers (AKS/ACA) | previous digest / ACA previous revision (§8.1) | minutes |
| App Service | slot swap back (§8.1) | minutes |
| VMSS | previous image version + instance reimage (§8.1) | 10–20 min |
| Infrastructure | apply previous git SHA (§8.2) | 15–60 min |
| APIM config | apply previous SHA / revision revert (§8.3) | minutes |
| Data | backup restore per runbook (§8.4, doc 06) | per RPO |

## 9. Local developer loop (shift-left)

```bash
pre-commit install          # gitleaks + fmt + lint on every commit
make test                   # unit tests + coverage gate (same as CI)
make scan                   # trivy fs + checkov locally, same configs as CI
terraform fmt/validate      # pre-push hook
```

Same tools, same config files (`security/`), so "works locally" ≈ "passes CI".

Next: security design → [05-Security-by-Design.md](05-Security-by-Design.md).
