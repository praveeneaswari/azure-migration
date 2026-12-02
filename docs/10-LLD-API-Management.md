# 10 — API Management (the AWS API Gateway equivalent)

**Audience:** engineers + architects
**Companion to:** docs/02 §4 (ingress), docs/03 (compute options), docs/05 §1
(secrets/authN), docs/08 (cost audit)

**Verdict:** teams arriving from AWS look for API Gateway and find **Azure API
Management (APIM)** — same job (front door, throttling, usage plans, auth,
observability), different pricing model. This package deploys it in **both
IaC languages** (`infra/terraform/modules/apim/` + `infra/bicep/modules/apim.bicep`),
default **ON** in every environment because the **Consumption tier costs $0
while idle** — it bills per call, so an idle gateway never trips the docs/08
cost audit. Prod runs **Standard** for the 99.9% SLA and exclusive static
egress IPs.

---

## 1. Feature mapping: AWS API Gateway → Azure APIM

| AWS API Gateway | Azure API Management | Shipped here |
|---|---|---|
| REST API + resources/methods | API + operations (`url_template`, `method`) | `sample-api` (`path: api`) with `GET /v1/items`, `GET /v1/items/{itemId}` |
| Stage (`api-id.execute-api.../prod`) | Gateway URL + API **revision** (`<gw>/api/...`) | revision `1`; gateway `apim-<prefix>-<sub6>.azure-api.net` |
| Stage variables | **Named values** (`{{name}}` in policies) | `{{sample-backend}}` → App Service FQDN |
| Usage plan + API key | **Product** + **subscription key** | `starter` product, subscription required |
| Throttling (rate/burst) | `<rate-limit>` / `<burst-limit>` policy | 100 calls/min per subscription key |
| Usage plan quota | Product subscription quota (`quota` policy) | add `<quota>` when a metered tier is sold |
| Lambda/WAF authorizer | Policy: `validate-jwt` (Entra ID), `validate-client-certificate`, external | commented `validate-jwt` sample ready to enable (§5) |
| Request/response mapping (`VTL`) | Policy: `set-header`, `rewrite-uri`, `set-body`, `liquid` templates | `X-Content-Type-Options` outbound header |
| VPC link (private integrations) | VNet injection (Premium/Developer) or internal App GW/ACA | prod can move to VNet mode later (§4) |
| CloudWatch access logs | **GatewayLogs** → Log Analytics + App Insights diagnostics | shipped (same observability pattern as every module) |
| WAF in front | Azure Front Door / App Gateway WAF in front of APIM | see §7 |
| API keys per client | Subscription keys per subscription (primary/secondary) | §6 |

Conceptual difference worth internalising: AWS API Gateway is **one service
per region per account with stages**; APIM is a **standalone service resource**
(a gateway you deploy) that hosts many APIs. You deploy/size the gateway first,
then define APIs on it.

## 2. Wiring in this package

```
client
  │  HTTPS + Ocp-Apim-Subscription-Key
  ▼
APIM (Consumption dev/uat/sandbox · Standard prod)   ← docs/10
  │  policy: rate-limit 100/min → CORS → set-backend-service {{sample-backend}}
  ▼
App Service  app-<prefix>-web.azurewebsites.net
  access restriction: Deny default + allow App Gateway subnet
                      + allow APIM egress IPs (Standard/Premium/Developer)
  │
  └─ sample-app: GET /api/v1/items, /api/v1/items/{id}
```

Dependency direction is deliberately one-way: the backend URL is **derived from
naming** (`app-<prefix>-web.azurewebsites.net` is deterministic), so `apim →
appservice` never creates a cycle — `appservice` consumes only APIM's *egress
IP list* for its access-restriction rule.

Files:

| Language | Module | Root wiring |
|---|---|---|
| Terraform | `infra/terraform/modules/apim/main.tf` | `deploy_apim`, `apim_sku`, `apim_capacity` in `root/{main,variables,outputs}.tf` |
| Bicep | `infra/bicep/modules/apim.bicep` | `deployApim`, `apimSku`, `apimCapacity` in `main.bicep` |

Both ship: gateway, named value, API + 2 operations, `starter` product +
product/API association, API policy (throttle, CORS, backend rewrite, JWT
sample), App Insights logger + API diagnostic, `GatewayLogs` → Log Analytics,
outputs (`apim_gateway_url`, `apim_api_url`, `apim_portal_url`).

## 3. The policy (the "integration request mapping")

Static XML in both modules; the backend host travels as the named value:

```xml
<inbound>
  <base />
  <rate-limit calls="100" renewal-period="60" />     <!-- usage-plan throttle -->
  <cors>...</cors>
  <set-backend-service base-url="{{sample-backend}}" />
  <!-- validate-jwt ... (§5) -->
</inbound>
```

Named values are the APIM answer to stage variables and keep policies
environment-agnostic — the same static XML works in dev and prod because only
the named value differs per environment.

## 4. Tier, cost, and backend reachability

| Tier | Cost | SLA | Egress IPs | Used for |
|---|---|---|---|---|
| **Consumption** | ~$0.035/10k calls, **$0 idle** | none | shared, **no deterministic list** | dev, uat, sandbox (default) |
| Developer | ~$0.05/hr | none | exclusive statics | cheap integration testing |
| Basic | ~$0.14/hr | 99.9% | exclusive statics | small steady load |
| **Standard** | ~$0.50/hr + unit | **99.9%** | exclusive statics (auto-wired) | **prod** |
| Premium | ~$0.50/hr+ / multi-region | 99.99% | exclusive statics + VNet injection | later: private backends, DR |

Cost-audit position (docs/08): Consumption has **zero standing cost**, so
`deploy_apim = true` in every env is compatible with the −87% non-prod trim.
Prod pays for the Standard tier deliberately (SLA + static IPs), like it pays
for the firewall.

### Backend allow-path (App Service access restrictions)

The App Service denies by default (`ip_restriction_default_action = "Deny"`)
except the App Gateway subnet. APIM calling it needs an explicit allow:

| Tier | Rule applied automatically |
|---|---|
| Developer / Basic / Standard / Premium | module outputs `public_ip_addresses` → one `ip_restriction` per IP (priority 110+, **both prod and staging slots** so a slot swap can't lose it) |
| **Consumption** | **no deterministic egress IPs exist** — nothing to allow. Remedies: (a) tier up to Developer+ for the backend hop, (b) put an `AzureCloud` service-tag allow on the app for the duration of a test window, (c) place Front Door/App Gateway (which *is* allow-listed) in front of APIM, (d) move the backend to a path that isn't restriction-gated (e.g. ACA internal + APIM VNet injection on Premium) |

This is the single real behavioural difference between AWS and Azure here: in
AWS you'd allow the API Gateway VPC-link/eni or a NAT path; in Azure on
Consumption the egress IPs are shared and unpublished — plan the backend rule
accordingly (test windows use remedy (b), prod uses tier up).

## 5. Security (docs/05 alignment)

- **Subscription key** required on the API (usage-plan parity) — clients send
  `Ocp-Apim-Subscription-Key`. Keys live in Key Vault references, never in git
  (docs/05 §1).
- **JWT validation** ready to enable: uncomment `validate-jwt` in the policy,
  point `<openid-config>` at your Entra ID tenant's `v2.0` metadata, and set
  `audience`/`issuer` to the app registration. Gateway rejects tokens before
  they reach the app.
- **No secrets in policies** — backend auth uses managed identity /
  `Authorization` headers injected from named values (marked secret).
- TLS 1.2 floor and `https_only` on the backend (docs/05 §3), plus
  `X-Content-Type-Options: nosniff` added outbound by the policy.
- GatewayLogs feed Log Analytics → same alerting/hub pattern (docs/04, docs/05).

## 6. Smoke test

```bash
# 1. create a subscription for a client (scope = product)
az apim subscription create \
  --resource-group rg-nw-dev-spoke \
  --service-name apim-nw-dev-<sub6> \
  --name client-acme \
  --scope "/subscriptions/<sub>/resourceGroups/rg-nw-dev-spoke/providers/Microsoft.ApiManagement/service/apim-nw-dev-<sub6>/products/starter" \
  --display-name "ACME Corp"

# 2. call the API through the gateway (no key = 401)
KEY=$(az apim subscription show --resource-group rg-nw-dev-spoke \
  --service-name apim-nw-dev-<sub6> --name client-acme \
  --query primaryKey -o tsv)

curl -sS "https://apim-nw-dev-<sub6>.azure-api.net/api/v1/items?limit=5" \
  -H "Ocp-Apim-Subscription-Key: $KEY"
# throttle check: 101 calls within a minute -> 429 with Retry-After
```

Gateway URL, portal URL and API URL are root outputs
(`apim_gateway_url` / `apim_portal_url` / `apim_api_url`).

## 7. Alternatives considered

| Option | Why not (for this package) |
|---|---|
| **Azure Front Door** | CDN/WAF + global load balancing first, API governance second; no per-API policy engine like APIM's. Best *in front of* APIM for public prod entry — pairs with WAF (docs/05). |
| **Application Gateway (WAF v2)** | L7 LB, good TLS offload + WAF, but no usage plans/keys/throttle policies. Already the ingress for ACA/AppGW paths (docs/02 §4) — orthogonal to API productisation. |
| **NGAPIM / self-hosted gateway** | Extra VM/cluster cost — fails the cost audit for no benefit at this scale. |

Recommendation stands: **APIM as the API gateway**, Front Door + App GW WAF
where public/WAF exposure is required, exactly the AWS pattern of API Gateway
behind CloudFront/WAF.

## 8. Rollout checklist

1. `deploy_apim = true` (already default in all four envs) and pick the tier
   per §4 — prod `apim_sku = "Standard"` is pre-set in both `prod.tfvars` and
   `prod.bicepparam`.
2. Apply — APIM takes ~15–30 min to create (Consumption fastest).
3. Create client subscriptions (§6), share gateway URL + key out of band.
4. Enable `validate-jwt` when the Entra app registration exists.
5. When the app is public/locked down differently, revisit §4's backend
   allow-path table.
6. **Rollback:** APIM config is 100% IaC — a bad policy/API change reverts by
   re-applying the previous git SHA through P1/P2; ad-hoc portal edits revert
   via API → Revisions → *Revert to this revision* (docs/04 §8.3).
