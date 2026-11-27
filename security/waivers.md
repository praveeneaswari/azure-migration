# Security waivers (docs/05 §6)

Two-person rule: security lead + platform lead. Max 90 days. Overdue waivers
alert in the weekly security review and the pipeline gate reverts automatically.

| ID | Control | Scope | Reason | Owner | Approved by | Expires |
|----|---------|-------|--------|-------|-------------|---------|
| WA-001 | Checkov CKV_AZURE_35 (ACR public network access) | `infra/terraform/modules/security` | Pipeline pushes need public ACR until ExpressRoute + private endpoint lands | platform | (pending) | (set date ≤ 90d) |

## How a waiver narrows (never disables) a gate

- **Trivy/Checkov:** add a scoped `.trivyignore` entry with an expiry comment:
  `CVE-XXXX-YYYY # WA-00N expires 2026-12-31`
- **ZAP:** change `FAIL` → `WARN` for the single rule ID in
  `security/zap/zap-rules.conf`, with the waiver ID in a comment.
- **Kyverno:** use a namespaced exemption via a `Policy` (not ClusterPolicy)
  in the app namespace, scoped to one workload.

Never edit the gate itself to "make it pass".
