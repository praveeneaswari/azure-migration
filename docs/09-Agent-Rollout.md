# 09 — Autonomous Rollout: Can an AI Agent Deploy This from Git, Untouched?

**Audience:** platform team + management · **Companion to:** docs/04 (CI/CD),
docs/08 (cost), pipelines/github-actions/

## 1. Verdict

**Yes — after a one-time ~30-minute setup, this repo deploys itself with zero
manual fiddling, and an AI agent can drive it end-to-end.** The repo already
contains the three missing pieces:

| Trigger | What happens | Manual touch |
|---|---|---|
| **Merge to `main`** (agent opens PR → CI green → merge) | P1 runs: fmt → validate → tflint → **Checkov** → **Trivy** → **gitleaks** → plan → **OPA fail-closed policy** → apply **dev** automatically → apply **uat** (1 approval) → apply **prod** (2 approvals) | uat/prod approvals only — by design |
| **`workflow_dispatch`** (agent or human presses the button) | P1 applies any single env on demand: `gh workflow run infra-terraform.yml -f environment=dev` | none for dev |
| **Direct IaC run** (agent shell with OIDC login) | `terraform apply -var-file=envs/<env>.tfvars` or `az deployment sub create … -p envs/<env>.bicepparam` | none |

There is **no portal clicking, no SSH, no hand-carried state** anywhere in the
path. Everything an agent needs is in git.

## 2. The one-time setup a human must do (can't be skipped)

An agent cannot create accounts or give itself Azure permissions — these are
the only manual steps, all ~30 minutes, all done once:

| # | Step | Command / place |
|---|---|---|
| 1 | Azure subscription(s) with billing | portal (identity + card required — same as SANDBOX.md §1) |
| 2 | Service principal + **federated credential** for GitHub OIDC (no secret!) | `az ad sp create-for-rbac --role contributor --scopes /subscriptions/<id> --name sp-lz-deploy` then add a federated credential whose issuer is `https://token.actions.githubusercontent.com` |
| 3 | Remote state storage (one-off) | `az storage account create …` + `terraform { backend "azurerm" {} }` |
| 4 | GitHub Environments + variables | repo **Settings → Environments**: `lz-dev` (no rules), `lz-uat` (1 reviewer), `lz-prod` (2 reviewers); add `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` as environment **variables** |
| 5 | Copy pipeline YAML | `pipelines/github-actions/*.yml` → `.github/workflows/` |

After that, **every subsequent deploy is autonomous** — the agent never sees a
credential: `azure/login@v2` exchanges the OIDC token at run time
(docs/04 §6), and the state file lives in Azure Storage.

## 3. What the agent does (runbook)

```bash
# 1. branch + change + validate locally
git checkout -b feat/add-waf-rules
terraform -chdir=infra/terraform/root fmt -check -recursive
terraform -chdir=infra/terraform/root validate
bicep build infra/bicep/main.bicep --stdout > /dev/null

# 2. open PR → CI runs the full security strip (docs/05 §1) automatically
gh pr create --fill
gh pr checks --watch                 # Checkov/Trivy/gitleaks/OPA must be green

# 3. merge → P1 rolls dev out by itself; uat/prod pause for human approval
gh pr merge --squash
gh run watch                          # follow apply → dev

# 4. or drive any env directly (on-demand dispatch, docs/04 §3)
gh workflow run infra-terraform.yml -f environment=uat
gh run watch

# 5. prove it
terraform -chdir=infra/terraform/root output -json
az deployment sub list --query "[].{name:name,state:properties.provisioningState}"
```

An agent doing steps 1–4 is fully autonomous; step 3's uat/prod pause is an
**environment approval** — a human clicks once (or you set the environment to
auto-approve if you accept the risk).

## 4. Safety rails that make "untouched" acceptable

| Rail | Where | Effect |
|---|---|---|
| Fail-closed plan policy | `security/conftest/policy.rego` | any deny (public IP, missing tags, disabled logging, soft-delete off) blocks the PR |
| IaC SAST | Checkov + Trivy config in P1/P2 | HIGH/CRITICAL misconfig blocks |
| Secrets scan | gitleaks on every PR | a leaked key stops the rollout before Azure ever sees it |
| Human gates | GitHub Environments `lz-uat`/`lz-prod` | dev-only is automatic; uat = 1 reviewer, prod = 2 |
| Env isolation | one tfvars/bicepparam per env | an agent targeting `dev` physically cannot write `prod` |
| Concurrency group | P1 `concurrency:` | two rollouts can't race on state |
| prod guard | `nonprod-start-stop.ps1` throws on `prod` | schedule can never touch production |
| Drift detection | merge-diff → `terraform plan` in PR | portal changes show up as code diffs on the next run |

## 5. Scheduling options compared (start/stop, docs/08 §3)

| Option | Pros | Cons |
|---|---|---|
| **GitHub Actions cron (chosen — P5)** | zero Azure setup, same OIDC, visible in PR history | disabled after 60 days of repo inactivity |
| Azure Automation runbook | first-party scheduler, runs in Azure | extra account + runbook to manage |
| Logic App on recurrence | visual, easy to extend (Teams alert) | another resource to govern |
| `az aks stop` via portal | manual | doesn't scale, nobody does it on Friday evening |

## 6. What is still manual — forever

1. **Creating the Azure account / billing** (identity verification).
2. **First-time OIDC federation + state backend** (§2 — one-off).
3. **uat/prod approvals** — intentional; removing them = fully unattended prod,
   which is a risk decision for management, not an engineering gap.
4. **The 60-day scheduled-workflow refresh** (or switch to Automation, §5).

Everything else — build, scan, plan, apply, rollback (state version), cost
schedule — is already in git.
