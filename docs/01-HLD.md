# 01 — High-Level Design: On-Premises to Azure Migration

**Status:** Draft for management review · **Owner:** Azure Infrastructure & Microservices Architecture ·
**Decision required:** compute platform (4 options compared in §5), budget envelope, wave-1 scope

---

## 1. Executive summary

We propose migrating line-of-business applications from our on-premises datacentres to Azure using
a **hub-and-spoke landing zone**, **infrastructure-as-code in both Terraform and Bicep**, and
**DevSecOps pipelines that make security a gate, not an afterthought**. Applications will run on
one of four candidate platforms — the choice is staged for management decision with a full
comparison in §5 and [03-LLD-Compute-Options.md](03-LLD-Compute-Options.md).

**What we are asking for**

| # | Decision | Recommendation |
|---|---|---|
| D1 | Compute platform for wave 1 | Phased: rehost (VMSS) where the app can't change, Container Apps/ AKS where it can — matrix in §5 |
| D2 | Connectivity | Site-to-site VPN now, ExpressRoute upgrade path when sustained throughput > 1 Gbps or compliance requires it |
| D3 | Budget envelope | Landing zone ~1 month; per-app cost model in §8 (placeholders to be filled from Azure Migrate assessment) |
| D4 | Timeline | 6 months to prod cutover of wave 1, hypercare 4 weeks |

**Why now (business drivers)**

- **Capacity & cost:** on-prem capex refresh cycles vs. elastic pay-as-you-go; datacentre lease/renewal decision window.
- **Release velocity:** current release lead time measured in weeks (change windows, manual config); target is daily/weekly via CI/CD.
- **Resilience:** current DR depends on a second datacentre with untested failover; target is zone-redundant PaaS with measured RTO/RPO.
- **Security posture:** patching and vulnerability remediation are manual and slow; target is automated patching, continuous scanning, and a documented control set mapped to a compliance framework.
- **Skills:** containers and Kubernetes are already used in parts of the estate; standardising on Azure removes per-platform toil.

## 2. Current state (as-is)

```mermaid
flowchart LR
    U[Users / Partners] --> FW[Perimeter firewall + VPN concentrator]
    FW --> LB[Hardware load balancers]
    LB --> VM1[App VMs - manually built]
    LB --> VM2[App VMs - manually built]
    VM1 --> DB[(On-prem DB cluster)]
    VM2 --> DB
    OPS[Ops team] -. manual changes .-> VM1
    VM1 -.-> BKP[Nightly tape/replica backup]
```

Pain points feeding the business case:

| Area | Today | Cost of staying |
|---|---|---|
| Provisioning | Weeks (procure → rack → build → configure) | Missed delivery dates |
| Scaling | Fixed capacity, over-provisioned for peaks | Idle capex |
| DR | Manual runbooks, failover untested this year | Unknown RTO (days) |
| Security | Quarterly patch cycles; findings aged 90+ days | Audit findings, breach exposure |
| Releases | Change windows, manual steps, rollback by hand | Low frequency, high risk |
| Observability | Tool sprawl, alert fatigue | Slow MTTR |

## 3. Target state (to-be)

```mermaid
flowchart TB
    subgraph Internet
        U[Users / Partners]
    end
    subgraph Azure["Azure - hub and spoke"]
        FD[Front Door / App Gateway WAF v2]
        subgraph Spoke["Spoke: application landing zone"]
            CO[Chosen compute option<br/>AKS / Container Apps / App Service / VMSS]
            PE[Private endpoints<br/>SQL, Storage, Key Vault, Cache]
        end
        subgraph Hub["Hub: shared services"]
            AF[Azure Firewall Premium<br/>IDPS + TLS inspection]
            VPN[S2S VPN Gateway<br/>→ ExpressRoute later]
            BAS[Azure Bastion]
            MON[Log Analytics + Azure Monitor<br/>Sentinel + Defender for Cloud]
        end
        CO --> AF
        CO --> PE
    end
    U --> FD --> CO
    AF <--> VPN <--> OP[(On-premises<br/>10.0.0.0/8)]
    MON -. collects .-> AF
    MON -. collects .-> CO
```

Design principles:

1. **Zero Trust** — no implicit network trust; private-by-default, authenticated and authorised everywhere.
2. **Hub-and-spoke** — shared services (firewall, DNS, Bastion, VPN) centralised; app teams get a self-contained spoke.
3. **Everything as code** — network, firewall, compute, policies, pipelines, cluster manifests. No portal clicks.
4. **Security at every stage** — see [05-Security-by-Design.md](05-Security-by-Design.md); each pipeline has a gate that can stop a release.
5. **Platform as product** — landing zone modules are versioned, tested, and consumed by app teams via pipeline parameters.

## 4. Landing zone & governance

| Layer | Contents | IaC |
|---|---|---|
| Platform / connectivity | Hub VNet, Azure Firewall, VPN/Bastion, DNS | `infra/terraform/modules/{network,firewall,connectivity}` |
| Shared services | Key Vault, ACR, Log Analytics, Azure Policy, Defender plans | `modules/{security,monitoring}` |
| Application landing zones | Spoke VNet, NSGs, compute modules | `modules/{network,aks,containerapps,appservice,vmss}` |

Governance guardrails (enforced as code, exceptions via documented policy exemption workflow):

- **Azure Policy** custom definitions in `modules/security`: deny public IPs on NICs, deny disabled diagnostic logging, require `env`/`costcenter` tags, deny storage blob public access.
- **RBAC** least-privilege: owners ≠ contributors; pipeline identities get only the roles they deploy with (OIDC federation, no stored secrets).
- **Tagging taxonomy:** `env` (dev/uat/prod), `costcenter`, `owner`, `workload`, `dataclassification` (public/internal/confidential).
- **Subscription model (target):** Management / Connectivity / Identity / Landing-zone subscriptions per environment. *The sample code deploys one subscription per environment for simplicity; the module boundaries are the seam for splitting later.*

## 5. Compute options — summary (detail in doc 03)

| Criteria | AKS | Container Apps | App Service (containers) | VM rehost (VMSS) |
|---|---|---|---|---|
| Ops overhead | High (cluster lifecycle) | Low (serverless) | Very low | Medium (OS patching) |
| Microservice fit | Excellent (service mesh, sidecars, HPA/KEDA) | Very good (KEDA, revisions) | Fair (scale rules, no sidecars) | Poor (monolith per VM) |
| Networking control | Full (CNI overlay, NetworkPolicy, egress control) | Good (VNet injection, internal env) | Fair (VNet integration, access restrictions) | Full (it's a VM) |
| Blast radius / isolation | Namespaces + mTLS | Apps isolated per container app | App = plan | VM = OS |
| Migration effort | High (containerise, manifests) | Medium (Dockerfile + YAML) | Medium (Dockerfile + config) | Low (image replication) |
| Cost profile | Fixed cluster + nodes | Per-vCPU/sec, scales to zero | Fixed plan | Fixed VMs |
| Fit with wave-1 goal | Later waves | Strong candidate | Strong candidate | Strongest for lift-and-shift |
| **Recommended for** | Complex estates, mesh needed, teams with K8s skills | Default for containerised apps | Simple web/API apps, lowest ops | Apps that cannot change now |

**Recommendation for the deck:** adopt a **phased path** — wave 1 rehosts what can't change and
containerises what can (Container Apps or AKS per app assessment), wave 2 deepens containerisation,
wave 3 retires the datacentre. Management selects the steady-state target from this table.

## 6. Migration strategy (6R)

| R | Strategy | Where used |
|---|---|---|
| **Rehost** | VM image replication → Azure VMSS | Legacy apps with no change window; wave 1 bulk |
| **Replatform** | Keep code, move to managed DB/cache (Azure SQL, Redis) | Data tier modernisation |
| **Refactor** | Containerise, deploy to Container Apps / AKS | Apps with active development |
| **Rebuild** | Rewrite as microservices | Selective, business-driven only |
| **Replace** | SaaS (e.g. email, CRM) | Out of migration scope unless approved |
| **Retain** | Stay on-prem (mainframe-adjacent, latency-bound) | Documented exceptions |

Assessment pipeline: **Azure Migrate** (discovery + dependency mapping + sizing) → app
rassessment questionnaire → R-decision per app → wave assignment. The runbook is
[06-Migration-Runbook.md](06-Migration-Runbook.md).

## 7. Security posture (summary — full design in doc 05)

Defence in depth with an explicit tool at every stage:

| Stage | Controls |
|---|---|
| Design | Threat model (STRIDE) per app; security requirements as pipeline policy |
| Code | gitleaks (secrets), SonarQube quality gate (SAST/security hotspots), Semgrep, SCA (Dependency-Check/Dependabot), Checkov/Trivy for IaC |
| Build | Trivy image scan (fail on CRITICAL/HIGH), Syft SBOM, **cosign image signing** |
| Deploy | Kyverno admission (signature required, deny `:latest`, resource limits), Azure Policy at subscription |
| Pre-prod | **OWASP ZAP DAST** baseline+full against staging; API fuzzing; pen test before prod go-live |
| Edge | Azure WAF v2 / Front Door: OWASP CRS, bot manager, custom rules |
| Runtime | Defender for Cloud/Containers/AppService, Azure Firewall IDPS, Microsoft Sentinel (SIEM/SOAR), Monitor alerts |
| Continuous | Nightly image rescan, weekly full DAST, policy compliance dashboard, vuln SLAs (§8 of doc 05) |

## 8. Cost model (framework — fill from Azure Migrate)

| Component | Unit | Assumption placeholder |
|---|---|---|
| Hub (Firewall Premium, VPN GW, Bastion, DNS) | ~USD/ mo fixed | _fill_ |
| Landing zone per env (LA, Policy, Defender) | ~USD/ mo fixed | _fill_ |
| Compute (per option) | per app | _fill_ (AKS: node count × VM size; ACA: vCPU/sec; App Service: plan SKU; VMSS: VM size × count) |
| Data (SQL/Storage/Backup) | per app | _fill_ |
| Egress | GB | _fill_ (egress via firewall adds inspection cost — size TLS inspection deliberately) |
| One-off | — | Azure Migrate tooling, landing-zone build, pilot app, pen test |

FinOps controls: budgets + alerts per env, `costcenter` tag enforced by policy, monthly showback
report from Cost Management, scheduled start/stop for non-prod.

## 9. Timeline (indicative)

| Phase | Duration | Contents |
|---|---|---|
| 0 — Mobilise | 2 weeks | Landing zone IaC, pipelines, security tooling stood up, Azure Migrate configured |
| 1 — Discover & assess | 4 weeks | Agentless + agent discovery, dependency map, R-decision per app, wave plan |
| 2 — Pilot | 4 weeks | 1–2 low-risk apps through the full pipeline incl. DAST and pen-test rehearsal |
| 3 — Wave 1 cutover | 8 weeks | Rehost + first containerised apps, cutover weekends, hypercare |
| 4 — Wave 2–3 | 12 weeks | Remaining apps, datacentre drain, ExpressRoute decision, decommission plan |
| Hypercare (per wave) | 4 weeks | Daily ops review, tuning, security findings burn-down |

## 10. Risks & mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Address-plan overlap with on-prem | Connectivity failure | Azure Migrate dependency map + IPAM review before hub build; ranges carved from `172.16.0.0/12` |
| Compute option chosen too early | Rework | All 4 options built as modules; wave 1 = reversible decisions |
| Latency-sensitive app breaks | Business outage | Latency test in pilot; keep rehost option; hybrid connectivity retained |
| Security gate slows delivery | Team resistance | Quality gates are fast (< 5 min PR); exceptions via time-boxed, audited waiver |
| Key-person dependency (this design) | Delivery risk | Everything in code + docs in this repo; pair during wave 1 |
| Scope creep (rebuild during migration) | Timeline slip | R-decision discipline: refactor only where the business funds it |
| DAST findings block release late | Delay | Shift DAST to every PR-deployed dev environment, not just pre-prod |

## 11. Success metrics

| Metric | Baseline (as-is) | Target |
|---|---|---|
| Provisioning lead time | weeks | < 1 day (pipeline) |
| Release frequency | monthly | weekly+ |
| Change failure rate | _measure_ | < 15% |
| MTTR (P1) | hours–days | < 1 hour (prod) |
| Critical vuln age | 90+ days | < 7 days (prod), < 24 h (internet-facing) |
| DR failover test | untested this year | quarterly, automated |
| % workloads IaC-managed | ~0% | 100% of migrated apps |

## 12. Related documents

- Network/firewall detail → [02-LLD-Network-Firewall.md](02-LLD-Network-Firewall.md)
- Compute decision → [03-LLD-Compute-Options.md](03-LLD-Compute-Options.md)
- Pipelines → [04-LLD-CICD.md](04-LLD-CICD.md)
- Security full design → [05-Security-by-Design.md](05-Security-by-Design.md)
- Execution runbook → [06-Migration-Runbook.md](06-Migration-Runbook.md)
- Presentation outline → [07-Management-Deck.md](07-Management-Deck.md)
