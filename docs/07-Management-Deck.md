# 07 — Management Deck: Slide-by-Slide Outline

**Audience:** executive management. **Length:** 12 slides + 4 backup. **Time:** 20 min + 10 min Q&A.
Every slide has: the message, the content, and speaker notes. Numbers marked *fill* come from
Azure Migrate after phase 1 — present the framework now, exact figures after assessment.

---

### Slide 1 — Title
**Message:** "Moving our applications to Azure — recommendation and decision requested."
- Title, date, presenter, "Decision: platform choice, budget envelope, wave-1 scope"
- Notes: 30 seconds; state upfront that today we need four decisions (list them).

### Slide 2 — Why now
**Message:** staying on-premises costs more than migrating.
- 5-row pain table (from HLD §2): provisioning weeks → days; DR untested; patch cycles 90+ days;
  release lead time weeks; datacentre lease/renewal window *fill*
- Notes: frame as risk + cost, not technology. One sentence per row.

### Slide 3 — What we propose (one picture)
**Message:** hub-and-spoke landing zone, everything as code, security in the pipeline.
- Target-state diagram (HLD §3) — no detail, one glance
- Three principles under it: private-by-default · everything as code · security gates every stage
- Notes: "This is a platform, not a project — it serves every future app too."

### Slide 4 — Migration strategy
**Message:** we move in waves, cheapest-risk first; nothing big-bang.
- 6R table with counts: _fill_ apps rehost / replatform / refactor / retain
- Wave timeline strip (runbook §7): pilot → wave 1 → waves 2-3 → datacentre drain
- Notes: pilot = 2 apps, one per style; every wave has an exit gate.

### Slide 5 — Where the apps will run (the decision)
**Message:** four options are built and costed; we recommend choosing after the pilot.
- The comparison table (doc 03 §5) — 9 criteria, 4 options, weighted totals highlighted
- Recommendation line: **phased path — rehost what can't change, containerise what can,
  converge on the winner after measured pilot data**
- Notes: do NOT ask them to pick today; ask them to accept the matrix + pilot method.
  If pressed: Container Apps scores highest on defaults, AKS where mesh is needed.

### Slide 6 — Security: embedded, not bolted on
**Message:** every release passes through automated security gates; audit evidence is automatic.
- Stage strip: commit→gitleaks · PR→SonarQube/SAST/SCA · build→scan+sign · deploy→admission ·
  pre-prod→DAST · edge→WAF · runtime→Defender/Sentinel
- Vuln SLA row (doc 05 §5): critical internet-facing in 24 h vs today 90+ days
- Notes: this is the slide auditors and the CISO care about. Mention pen test + PDPA mapping.

### Slide 7 — Cost model
**Message:** pay-as-you-go with guardrails; exact numbers after assessment.
- Framework table (HLD §8): platform fixed cost per env, per-app compute by option, data, egress
- Guardrails: budgets+alerts, tag-enforced showback, non-prod scheduled shutdown
- Proof: cost audit (docs/08) already cut the non-prod run-rate ≈ **−87%** (≈ $2,510 → ≈ $335/mo) with zero design compromise
- Notes: give one worked example *fill* (e.g. "one2-vCPU app: on-prem amortised RM X vs Azure RM Y").

### Slide 8 — Timeline & gates
**Message:** 6 months to wave-1 cutover, with three go/no-go gates.
- Gantt strip (runbook §7) with gate A/B/C markers
- Exit criteria per gate in one line each
- Notes: gates are our protection against optimism; killing a bad wave early is success.

### Slide 9 — Risks
**Message:** the top five risks and what we already do about them.
- Table from HLD §10 (top 5): address overlap → verified plan; option regret → all four built;
  gate friction → gates < 5 min; key-person → code+docs in repo; scope creep → R-decision discipline
- Notes: invite challenge; risk register lives in the repo and is reviewed monthly.

### Slide 10 — What we need from you
**Message:** four decisions today.
- D1 compute decision path (accept matrix + pilot) · D2 VPN-now/ExpressRoute-later ·
  D3 budget envelope *fill* · D4 timeline approval (6 months)
- Each with our recommendation pre-checked
- Notes: this is the ask — get explicit yes/no per decision, record in minutes.

### Slide 11 — Success metrics
**Message:** we will report against these numbers monthly.
- Metrics table (HLD §11): provisioning weeks→<1 day; releases monthly→weekly; MTTR hours→<1 h;
  critical vuln age 90 d→7 d; DR untested→quarterly; IaC-managed 0%→100%
- Notes: baseline measured in phase 1 — honest numbers, not aspirational.

### Slide 12 — Next steps (first 30 days)
**Message:** we can start next week.
1. Mobilise: landing zone + pipelines + security tooling (2 weeks)
2. Discovery: Azure Migrate assessment (4 weeks, runs in parallel)
3. Pilot selection workshop with app owners (week 3)
4. First gate review (week 6)
- Notes: close with the single sentence: "Approve the pilot, and we bring measured numbers
  to the next review."

---

## Backup slides

**B1 — Compute matrix, full scoring** (doc 03 §5 with weights explained).
**B2 — Network topology + address plan** (doc 02 §1-2) for the technical attendees.
**B3 — Security gate detail** (doc 05 §1 matrix) for the CISO/auditor.
**B4 — Per-app assessment questionnaire** (runbook §9) — show what we'll ask app owners.

## Talking-point answers for likely questions

| Question | Answer |
|---|---|
| "Why not just lift-and-shift everything?" | Cheapest wave-1, but locks in VM ops cost; we rehost what must, containerise what can, and let pilot data decide the target. |
| "Isn't Kubernetes overkill?" | For some apps, yes — that's why Container Apps and App Service are in the matrix; AKS is for the estates that need it. |
| "What about our data?" | Replatformed per app (Azure SQL/MI), private endpoints only, backup/restore tested before every cutover. |
| "Is our data safe (PDPA)?" | Private by default, classified by tag, encrypted, access-logged in Sentinel — mapped in doc 05 §4. |
| "How much will it cost?" | Framework today, real numbers after Azure Migrate assessment (phase 1, week 4); budgets enforced from day one. |
| "What if it fails?" | Pre-agreed rollback triggers, rehearsed backups, 72 h warm source; cutover is reversible in minutes. |
| "Why both Terraform and Bicep?" | Both module sets exist so teams aren't forced onto one tool; per environment we run one, never both on the same resources. |
