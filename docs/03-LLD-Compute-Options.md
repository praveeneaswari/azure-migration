# 03 — Low-Level Design: The Four Compute Options

**Purpose:** management selects the steady-state platform after reading §8. All four are fully
implemented in Terraform (`infra/terraform/modules/*`) and Bicep (`infra/bicep/modules/*`), gated
behind flags, so the decision is reversible until an app is actually deployed.

---

## 1. Option A — AKS (Azure Kubernetes Service)

```mermaid
flowchart LR
    AGW[App Gateway WAF v2] --> IN[AGIC ingress controller]
    IN --> S1[(service A)]
    IN --> S2[(service B)]
    S1 --> M[(mesh / mTLS)]
    S2 --> M
    subgraph nodepool[System node pool]
        N1[System 3 nodes]
    end
    subgraph upool[User node pool - per workload]
        U1[workload A pool]
    end
    N1 & U1 --> ACR[(ACR signed images)]
    K8S[kubelet + workload identity] --> KV[(Key Vault)]
```

| Aspect | Design |
|---|---|
| Network | Azure CNI **Overlay** (`network_plugin=azure`, `network_plugin_mode=overlay`, pod CIDR from address plan), outbound `userDefinedRouting` → firewall, NetworkPolicy = Cilium |
| Ingress | App Gateway WAF v2 in `appgw` subnet — platform rules by default, **AGIC** when enabled (see below) |
| Node pools | System pool (3× `Standard_D4s_v5`) + one user pool per workload team, autoscaled (KEDA + cluster autoscaler) |
| Identity | System-assigned identity per cluster; **workload identity** for pods (no secrets in manifests) |
| Images | ACR only, **cosign-verified at admission** (Kyverno), `:latest` denied |
| Security | Defender for Containers, pod security standards (restricted), sealed-secrets/Key Vault CSI for the odd legacy secret |
| GitOps | Flux add-on (optional flag) — cluster state = Git |
| Ops burden | **High**: upgrades (quarterly), node pool rotations, addon versions, cost tuning |
| When to choose | Many interdependent services, service mesh/mTLS needed, teams already K8s-fluent, per-team isolation via namespaces |

**Effort to first app:** 4–6 weeks (cluster + platform + first workload).

### AGIC wiring — and the one-routing-owner rule

The AGIC capability is fully built in both languages:

| Piece | Terraform | Bicep |
|---|---|---|
| Addon bound to an existing gateway | `modules/aks` `dynamic "ingress_application_gateway"` | `modules/aks.bicep` `addonProfiles.ingressApplicationGateway` |
| RBAC | `agic_appgw_contributor` (Contributor on the gateway) + `agic_subnet_network_contributor` (Network Contributor on its subnet), `skip_service_principal_aad_check` | same two grants with `principalType: 'ServicePrincipal'` |
| Toggle | root `deploy_agic` (validated: needs `deploy_appgw && compute_options.aks`) | root `deployAgic` param |

**Exactly one routing owner per gateway.** AGIC reconciles listeners, rules,
backend pools and certificates from the cluster's `Ingress` objects — so the
moment it is enabled it rewrites (and drops) the platform rules the
`appgateway` module ships:

- platform rules (default, `manage_routing = true`): `:80` → `:443` redirect,
  Key Vault TLS cert, `/healthz` probe, VMSS internal-LB backend — works with
  no application deployed;
- AGIC (`manage_routing = false`): everything derives from `Ingress` +
  TLS `Secret` in the cluster.

Both are built, so the flip is one line in `envs/prod.tfvars`
(`deploy_agic = true`) / `envs/prod.bicepparam` (`param deployAgic = true`),
**once the AKS app ships its Ingress resource and TLS secret**. Until then
leave it `false`: with AGIC on and no Ingress objects the gateway serves no
routes (502), and the VMSS rehost backend is no longer wired.

AGIC is `false` in **all four** environment files by default — it is a
per-environment routing decision, not a global one.

## 2. Option B — Azure Container Apps

```mermaid
flowchart LR
    ENV[Container Apps environment<br/>VNet-injected in cae subnet] --> A[revision A<br/>scale to zero]
    ENV --> B[revision B<br/>min 1]
    A & B --> ACR[(ACR signed images)]
    A & B --> KV[(Key Vault references)]
    IN[App Gateway / environment ingress] --> ENV
```

| Aspect | Design |
|---|---|
| Network | Environment VNet-injected (`cae` subnet), internal or external ingress, egress via UDR → firewall |
| Scale | KEDA: HTTP, queue, CPU rules; scale-to-zero on dev |
| Revisions | Blue/green per revision, instant rollback to previous revision |
| Identity | User-assigned managed identity per app; Key Vault references for secrets |
| Images | ACR, verified (container apps supports image trust via policy patterns; enforced by pipeline digest pinning) |
| Security | Defender for Containers, environment isolation per team/env |
| Ops burden | **Low** — no cluster to run; platform-managed |
| When to choose | Default for containerised microservices; event-driven workloads; teams that want containers without K8s |

**Effort to first app:** 1–2 weeks (environment + first app).

## 3. Option C — App Service (Linux, containers)

```mermaid
flowchart LR
    PLAN[App Service plan P1v3+] --> W1[web app - staging slot]
    PLAN --> W2[web app - prod slot]
    W1 <-->|swap| W2
    W2 --> ACR[(ACR via managed identity)]
    W2 --> VNET[VNet integration → appsvc subnet]
    ACCESS[Access restrictions] --> W2
```

| Aspect | Design |
|---|---|
| Network | VNet integration into `appsvc` subnet, access restrictions to App Gateway/Front Door IPs, private SQL via private endpoint |
| Scale | Plan-based scale out; slots for staging → production swap (instant rollback) |
| Identity | System-assigned; ACR pull via `container_registry_use_managed_identity` |
| Security | Defender for App Service, HTTPS-only, TLS 1.2 floor, FTPS disabled, basic-auth publishing off |
| Ops burden | **Very low** — pure PaaS |
| When to choose | Simple web/API apps, low ops appetite, no sidecar/mesh needs, classic CRUD services |

**Effort to first app:** 3–5 days.

## 4. Option D — VM rehost (VMSS)

```mermaid
flowchart LR
    MIG[VMSS - availability zone spread] --> OS[Replicated OS + app disks<br/>Azure Migrate]
    OS --> AGW[App Gateway] --> LB[Internal LB]
    MIG -. Azure Monitor Agent .-> LA[(Log Analytics)]
    MIG -. Update Manager .-> PATCH[Managed patching]
```

| Aspect | Design |
|---|---|
| Network | `workloads` subnet, load balancer / App Gateway in front, all management via Bastion + Azure Monitor Agent |
| Migration | Azure Migrate agent replication → delta sync → cutover weekend |
| Scale | VMSS manual/auto scale by metrics; availability zones in prod |
| Identity | System-assigned, managed identities for Key Vault/SQL (no creds on disk) |
| Security | Defender for Servers (plan 2: vulnerability assessment, JIT via Bastion), Update Manager for OS patches, no public RDP/SSH |
| Ops burden | **Medium** — OS patching, agent health, capacity tuning |
| When to choose | Apps that cannot change now (wave 1 bulk), licensed software tied to OS, latency-bound legacy services |

**Effort to first app:** 1–2 weeks including replication tuning (near-zero app change).

## 5. Side-by-side decision matrix

Weighted scoring — adjust weights with management, then score 1–5 per row.

| Criteria (weight) | AKS | Container Apps | App Service | VM rehost |
|---|---|---|---|---|
| Time to first workload (15%) | 2 | 4 | 5 | 4 |
| Ongoing ops burden — lower better (15%) | 1 | 4 | 5 | 3 |
| Microservice fit: mesh, sidecars, granular scaling (15%) | 5 | 4 | 2 | 1 |
| Network/security control (15%) | 5 | 4 | 3 | 4 |
| Migration effort for current estate — lower better (10%) | 2 | 3 | 3 | 5 |
| Cost efficiency at low volume (10%) | 2 | 4 | 3 | 2 |
| Team skills fit today (10%) | 3 | 3 | 4 | 4 |
| Vendor lock-in risk — lower better (5%) | 2 | 3 | 3 | 5 |
| Elastic scale + zero-downtime deploys (5%) | 5 | 5 | 4 | 3 |
| **Weighted total (max 5.0)** | **3.10** | **3.85** | **3.65** | **3.45** |

*Scores are the architecture team's starting point — re-score with management's weights.*

## 6. Recommended phased path (default recommendation)

```mermaid
flowchart LR
    W1[Wave 1<br/>0-3 months] --> W2[Wave 2<br/>3-6 months] --> W3[Wave 3<br/>6-12 months]
    W1 : rehost what can't change (D)<br/>containerise what can (B, some A)<br/>pilot1 app per option
    W2 : bulk rehost + containerise<br/>data tier replatform<br/>measure cost vs on-prem
    W3 : retire datacentre<br/>consolidate on chosen platform<br/>ExpressRoute decision
```

- **Wave 1 does not lock anything in** — all four platforms run side by side; the pilot apps
  generate the real ops/cost numbers.
- After wave 1: re-score the matrix (§5) with measured data → management confirms the
  steady-state platform → waves 2–3 converge on it.
- Migration mechanics per option: D via Azure Migrate; B/C via Dockerfile + pipeline; A via
  Dockerfile + Helm/Kustomize manifests (see `sample-app/`).

## 7. What ships in code for each option

| Option | Terraform | Bicep | Pipeline target | Sample manifest |
|---|---|---|---|---|
| AKS | `modules/aks` | `modules/aks` | `target: aks` | `sample-app/k8s/app.yaml` |
| Container Apps | `modules/containerapps` | `modules/containerapps` | `target: aca` | `sample-app/aca/app.yaml` |
| App Service | `modules/appservice` | `modules/appservice` | `target: appservice` | pipeline `az webapp config container set` |
| VM rehost | `modules/vmss` | `modules/vmss` | `target: vmss` | image baked by Azure Migrate / Packer |

Enable via flags — `compute_options` in `infra/terraform/root/*.tfvars`, `deploy*` params in
`infra/bicep/envs/*.bicepparam`. Only enabled options deploy; costs stay predictable.

## 8. Decision required from management

1. **Weights** for the matrix in §5 (or accept the defaults).
2. **Wave-1 pilot apps** (2 recommended: one "can't change", one "can containerise").
3. **Steady-state target** after wave 1 — or explicitly keep multi-platform with a cost of
   extra pipeline/skill surface.
4. **Budget ceiling per environment** to constrain SKUs (every module takes SKU variables).

Next: pipeline detail → [04-LLD-CICD.md](04-LLD-CICD.md).
