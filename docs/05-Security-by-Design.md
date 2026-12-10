# 05 — Security by Design: Controls at Every Stage

**Principle:** security is a *pipeline gate*, not a review meeting. Every stage below has an
enforced control, an owner, and a fail-closed default. Waivers exist, but they are time-boxed,
audited, and expire.

---

## 1. Tool placement matrix (the core artefact)

| Stage | Threat addressed | Tool(s) | Where configured | Gate behaviour |
|---|---|---|---|---|
| **Design** | Known anti-patterns, missing controls | STRIDE threat model per app; Microsoft Threat Modeling Tool; security requirements as pipeline policy | app repo `SECURITY.md` template | architecture review checklist before first PR |
| **Developer machine** | Secrets in code, style defects | **gitleaks** pre-commit, linters, `make scan` | `.pre-commit-config.yaml`, `security/gitleaks.toml` | commit blocked locally |
| **Commit / push** | Secrets pushed anyway | **gitleaks** CI job; GitHub secret scanning / Azure Repos secret detection | pipeline P2 stage Analyse | PR blocked |
| **Pull request — SAST** | Injection, unsafe code, vulnerabilities | **SonarQube** (quality gate: new bugs, security hotspots, coverage ≥ 80%, duplications) + **Semgrep** rulesets (optional second engine) | `security/sonar-project.properties`, Sonar server | **quality gate = FAIL blocks merge** |
| **Pull request — SCA** | Vulnerable dependencies | **OWASP Dependency-Check** / Trivy fs / Dependabot-Renovate PRs | pipeline P2, `security/trivy.yaml` | CRITICAL/HIGH blocks merge (grace window for dev, none for prod images) |
| **Pull request — IaC** | Cloud misconfiguration (public storage, open SG, no encryption) | **Checkov** + **Trivy config** + **tfsec rules** | pipeline P1/P2, inline policies | any HIGH blocks merge |
| **Pull request — plan policy** | Compliant-by-default infra | **OPA/Conftest** on `terraform plan` JSON | `security/conftest/policy.rego` | deny: public IPs on NICs, storage blob public access, missing tags, disabled logging |
| **Build — image** | Vulnerable base image | **Trivy image scan** (OS + language packages) | pipeline P2 stage Build | CRITICAL/HIGH → fail build |
| **Build — supply chain** | Tampered/unknown artifacts | **Syft SBOM** (CycloneDX) + **cosign** signature; ACR admin disabled, immutable tags | pipeline P2, ACR policy | unsigned artifact undeployable |
| **Deploy — admission** | Wrong/unsigned image, `:latest`, no limits, privileged pods | **Kyverno** policies: verify cosign signature, deny `:latest`, require resource limits/requests, require `app.kubernetes.io/*` labels, deny privileged/root | `security/kyverno-policies.yaml` | **admission webhook rejects the pod** |
| **Deploy — subscription** | Drift from baseline, untagged resources | **Azure Policy** custom definitions (deny public NIC IP, deny disabled diagnostics, require tags, deny blob public access) | `modules/security` | non-compliant deploy fails |
| **Pre-prod — DAST** | Runtime vulns (XSS, IDOR, broken auth) missed by SAST | **OWASP ZAP** baseline per deploy + full scan nightly; API fuzzing for REST/GraphQL | pipeline P2 stage DAST, `security/zap/` | ZAP FAIL → no promotion |
| **Pre-prod — pen test** | Chained/logical flaws | External/manual pen test before prod go-live and annually | schedule in runbook (doc 06) | findings must close or be risk-accepted by CISO |
| **Edge — runtime WAF** | Exploitation attempts, bots | **Azure WAF v2** on App Gateway/Front Door: OWASP Core Rule Set + bot manager + custom rules (geoblocking, rate limits) | `modules/network` / front-door config | blocks in line; alarms on triggered rules |
| **Runtime — compute** | Vulnerable VMs/containers, drift | **Defender for Cloud** (Servers, Containers, App Service, Storage, Key Vault, SQL, DNS), **Defender for Servers P2** (vuln assessment, baseline) | `modules/security` (pricing plans) | recommendations → work items |
| **Runtime — network** | C2 traffic, exfiltration, scans | **Azure Firewall Premium IDPS** (alert→block), TLS inspection per-app, forced tunnel of all egress | `modules/firewall` | alerts to Sentinel |
| **Runtime — detect & respond** | Active incidents | **Microsoft Sentinel** (SIEM/SOAR): connectors for Firewall, Defender, AAD, NSG flow logs, AKS; analytics rules + playbooks (block IP, disable user, page on-call) | `modules/monitoring` | MTTD/MTTR measured |
| **Runtime — secrets** | Credential leakage at rest | **Key Vault** + RBAC + soft-delete + purge protection; no secrets in env vars where KV reference works; rotation policy | `modules/security` | alerts on unusual reads (Sentinel) |
| **Identity** | Over-privilege, standing admin | Entra ID: **PIM** for privileged roles (just-in-time, approved), managed identities everywhere, workload identity for AKS, no service-principal passwords | Azure AD config | no standing admin |
| **Continuous — patch** | Unpatched CVEs | **Update Manager** (Azure) / node-image auto-upgrade (AKS) on schedule; weekly image rebuild pipeline re-scans old images | pipeline P3 | SLA breach → dashboard escalation |
| **Continuous — posture** | Configuration drift, new benchmarks | **Defender for Cloud Secure Score**, Azure Policy compliance, **kubescape** cluster baseline (optional), CIS Azure benchmark | dashboards | monthly security review |
| **Continuous — audit** | "Who changed what" | Diagnostic logs → LA → Sentinel; immutable pipeline approval records; git history | all | retained ≥ 1 year |

## 2. Security gates per pipeline (fail-closed)

```
P2 app pipeline:
  Analyse ── gitleaks ✗ ────────────────▶ BLOCK PR
           ├ SonarQube gate ✗ ──────────▶ BLOCK PR
           ├ SCA CRITICAL/HIGH ✗ ───────▶ BLOCK PR
           └ Checkov HIGH ✗ ────────────▶ BLOCK PR
  Build   ── Trivy image CRITICAL/HIGH ✗ ▶ BLOCK BUILD
           └ cosign sign failure ✗ ─────▶ BLOCK BUILD
  Deploy  ── Kyverno admission ✗ ───────▶ BLOCK DEPLOY (pod rejected)
  DAST    ── ZAP FAIL items ✗ ──────────▶ BLOCK PROMOTION
  Approval ─ human, 2 approvers for prod
  Post    ── Defender/Policy non-compliance ▶ alert + work item (not a blocker post-hoc)

P1 Terraform platform:
  fmt/tflint ✗ | Checkov ✗ | Trivy config ✗ | OPA plan policy ✗ | approval ✗ ─▶ BLOCK
```

Gates are deliberately **fast** (< 5 min added to a PR): a slow gate gets bypassed by people.

## 3. Threat model summary (platform, STRIDE)

| Threat | Example | Control |
|---|---|---|
| **S**poofing | Stolen SP credentials, fake images | OIDC (no secrets), cosign verify at admission, workload identity |
| **T**ampering | Modified IaC/artifact in transit | Signed commits optional, plan artifacts immutable, image digests, KV-backed state with RBAC |
| **R**epudiation | "I didn't deploy that" | Pipeline approval records, diagnostic logs, git SHA ↔ digest ↔ run ID chain |
| **I**nformation disclosure | Public storage, SQL exposed | Private endpoints, deny-public-IP policy, NSG default-deny, TLS 1.2 floor |
| **D**enial of service | Volumetric attack on app | WAF + Front Door/DDoS Standard + firewall IDPS + rate limiting |
| **E**levation of privilege | Pod escape, over-RBAC | Pod security restricted, no privileged containers (Kyverno), PIM, namespace RBAC, Defender for Containers |

Per-application threat models are produced during assessment (doc 06) for anything touching
personal or payment data (PDPA scope).

## 4. Compliance mapping (indicative)

| Framework | Evidence produced automatically |
|---|---|
| ISO 27001 A.8/A.5 | policy-as-code, RBAC/PIM, diagnostics, pipeline audit trail |
| CIS Azure Benchmark | Defender baselines + Azure Policy initiative |
| PDPA (Malaysia) | data classification tag, private endpoints, KV, access logs in Sentinel |
| Internal audit | monthly exports: policy compliance, Secure Score, vuln age, gate-waiver register |

## 5. Vulnerability management SLAs

| Severity | Internet-facing prod | Other prod | non-prod |
|---|---|---|---|
| CRITICAL | 24 h | 7 days | 14 days |
| HIGH | 7 days | 30 days | next sprint |
| MEDIUM | 30 days | 90 days | best effort |

Breaches auto-escalate via Sentinel playbook. Nightly rescan means a new CVE on a shipped image
appears on the dashboard within 24 h without waiting for a redeploy.

## 6. Exception (waiver) process

1. Request in `security/waivers.md`: control, scope, business reason, risk, expiry (≤ 90 days).
2. Approver: security lead + platform lead (two-person rule).
3. Recorded as a pipeline variable that *narrows* the gate (never disables it silently).
4. Expiry → gate returns automatically; overdue waivers alert in the weekly security review.

## 7. RACI (security controls)

| Control area | Responsible | Accountable | Consulted |
|---|---|---|---|
| Pipeline gates (SAST/SCA/DAST) | platform team | security lead | app teams |
| Admission policies (Kyverno) | platform team | security lead | app teams |
| Azure Policy baseline | platform team | security lead | governance |
| WAF rules & tuning | platform team | security lead | app teams |
| Sentinel detection/playbooks | security team | security lead | SOC |
| Pen test + remediation | app teams | CISO | security lead |
| Waivers | requester | security lead | CISO |

Next: execution runbook → [06-Migration-Runbook.md](06-Migration-Runbook.md).
