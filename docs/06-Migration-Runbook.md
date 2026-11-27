# 06 — Migration Runbook: Discover → Assess → Wave → Cut over → Hypercare

**Purpose:** repeatable execution playbook for each wave. One checklist per phase; nothing runs
without its exit criteria being met.

---

## 1. Phase 0 — Mobilise (2 weeks)

- [ ] Landing zone deployed to dev/uat/prod via `infra/terraform/root` (or Bicep) — pipeline P1 green
- [ ] Pipelines P1–P3 imported, OIDC federated credentials created, variable groups filled
- [ ] Security tooling live: SonarQube project, gitleaks, Checkov, Trivy, Kyverno, ZAP runner, Defender plans enabled, Sentinel connected
- [ ] Azure Migrate project created, collectors scheduled
- [ ] Address plan verified against real on-prem ranges (doc 02 §2) — sign-off by network team
- [ ] Tagging policy enforced; cost budgets + alerts set per env

**Exit:** platform team demo: empty app deployed end-to-end through all gates.

## 2. Phase 1 — Discover & assess (4 weeks)

| Step | Tool | Output |
|---|---|---|
| Agentless discovery | Azure Migrate (replication appliance) | VM inventory, sizing |
| Dependency mapping | Azure Migrate dependency view + OS agents | communication map (who talks to whom) |
| App questionnaire | template (doc §9) | tech stack, RTO/RPO, data sensitivity, owners |
| R-decision workshop | facilitation | per app: rehost / replatform / refactor / retain / retire |
| Wave assignment | rules below | wave 1/2/3 + pilot candidates |

**Wave assignment rules:**

- **Pilot (wave 0):** 1 low-risk app per candidate option (one "can't change" → VMSS, one
  containerisable → Container Apps/AKS). Proves every gate end-to-end.
- **Wave 1:** no cross-app data dependencies, business sign-off obtainable, standard tech.
- **Wave 2:** apps with data-tier replatform (SQL MI, Azure SQL), app-to-app dependencies.
- **Wave 3:** the hard ones (latency-bound, licensed, entangled) + datacentre drain.
- **Retain/retire:** documented with reason + revisit date.

**Exit:** signed wave plan + per-app RTO/RPO + cost estimate per app.

## 3. Per-app cutover checklist (run per app, per wave)

### 3.1 Pre-cutover (T-14 → T-1)

- [ ] Target infra deployed by pipeline (compute option per plan) — P1/P2 green
- [ ] App built & deployed to dev → **all gates green** (SonarQube, SCA, image scan, ZAP)
- [ ] UAT passed (functional, perf baseline, security smoke)
- [ ] Data migration rehearsed twice; cutover duration measured
- [ ] Backup taken + restore tested (this is the rollback path)
- [ ] Monitoring: alerts, dashboards, synthetic canary configured; on-call rota published
- [ ] DNS TTL lowered to 300 s
- [ ] Rollback criteria agreed (§4) and communicated to the business
- [ ] Cutover bridge booked (business + app + platform + security)

### 3.2 Cutover day

| Time | Action | Owner |
|---|---|---|
| T+0 | Freeze writes / maintenance mode on source | app team |
| T+5m | Final data sync (DMS / backup-restore / replication) | data lead |
| T+15m | Switch DNS / load-balancer backend to Azure | network |
| T+20m | Smoke tests + synthetic canary + security smoke (auth, TLS, WAF) | app + security |
| T+30m | Business validation (scripted UAT subset) | business |
| T+60m | Go / no-go decision | business owner |
| — | **If any rollback trigger fires → §4** | — |

### 3.3 Post-cutover (T+0 → T+72h)

- [ ] Hypercare standup daily (15 min): errors, latency, cost, security findings
- [ ] Old environment kept warm for 72 h (rollback window), then powered off
- [ ] Defender/Policy compliance checked; new findings triaged within SLA (doc 05 §5)
- [ ] Knowledge transfer to ops; runbook for *this app* committed to the app repo

## 4. Rollback triggers & procedure

**Trigger any → rollback:**

- Error rate > 5% for 10 min, or any P1 symptom (data corruption, auth outage)
- Smoke/security test failure that can't be hot-fixed in 30 min
- Business owner calls it

**Procedure:**

1. Bridge lead declares rollback (no debate — pre-agreed).
2. DNS/LB switch back to on-prem (TTL already low) **or** redeploy previous image digest /
   slot swap back / VMSS previous image (per option, doc 04 §8).
3. Data: restore from pre-cutover backup or reverse replication per app plan.
4. Incident record opened; post-mortem within 5 working days regardless of blame.

## 5. Hypercare (4 weeks per wave)

| Week | Focus |
|---|---|
| 1 | Daily standup; burn down alerts; tuning (WAF rules, scaling, dashboards) |
| 2 | Every-other-day; cost review #1 (right-size); security finding age check |
| 3 | Weekly; DR test for migrated apps (failover rehearsal) |
| 4 | Exit review: metrics vs doc 01 §11 targets → wave retrospective → next wave go/no-go |

## 6. RACI

| Activity | R | A | C | I |
|---|---|---|---|---|
| Landing zone & pipelines | platform | arch lead | security | app teams |
| Assessment & R-decision | app teams | arch lead | security, finance | exec sponsor |
| Cutover execution | app team + platform | business owner | security | all |
| Go/no-go | business owner | business owner | platform, security | exec |
| Rollback | platform | bridge lead | app team | business |
| Security gates & waivers | platform | security lead | app teams | audit |
| Wave exit sign-off | arch lead | exec sponsor | all leads | — |

## 7. Timeline (from doc 01 §9, with wave gates)

```
Month:  1        2        3        4        5        6        7-9      10-12
        [Phase 0 mobilise][Phase 1 assess][Pilot apps        ][Wave 1 cutover        ][Wave 2-3 + drain ]
                                     gate A: all gates green  gate B: pilot metrics  gate C: wave-1 exit
```

Gate A: pilot app passed every security gate + rollback rehearsed.
Gate B: pilot ops/cost data re-scores the compute matrix (doc 03 §5) → management confirms target.
Gate C: wave-1 metrics meet doc 01 §11 targets → wave 2 starts.

## 8. Decommission (end state)

- [ ] All apps migrated or formally retained/retired
- [ ] 30-day soak with source powered off (not deleted)
- [ ] Data shredded per retention policy; certificates/keys rotated
- [ ] Contract/lease exit per procurement; salvage/disposal evidence collected
- [ ] Final cost comparison: actual Azure run-rate vs on-prem TCO → benefits realisation report

## 9. App assessment questionnaire (template)

```
App name / owner / tier (1-4):
Tech stack (OS, runtime, middleware, DB, messaging):
Instances + size (current):
Peak vs average CPU/RAM/IO:
Dependencies (in/out, protocols, ports) — from Azure Migrate map:
Data sensitivity (public / internal / confidential / PDPA):
RTO ______ RPO ______ (current, actual tested):
Downtime window allowed for cutover:
Internet-facing? (Y/N → WAF + pen test mandatory if Y):
License constraints (OS-bound, socket-based):
R-decision proposed + business sign-off:
Target compute option + wave:
```

Next: presentation outline → [07-Management-Deck.md](07-Management-Deck.md).
