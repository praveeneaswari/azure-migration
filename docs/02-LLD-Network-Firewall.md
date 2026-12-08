# 02 — Low-Level Design: Network & Firewall

**Scope:** hub-and-spoke topology, address plan, subnets, NSGs, Azure Firewall policies, hybrid
connectivity (S2S VPN → ExpressRoute), DNS, ingress/egress flows. Mirrors
`infra/terraform/modules/{network,firewall,connectivity}` and the Bicep equivalents.

---

## 1. Topology

One hub per environment (dev / uat / prod), each with an application spoke. Hubs peer to spokes
with gateway transit; spokes do not peer to each other (east-west traffic either stays in the
spoke or hairpins the firewall by route).

```mermaid
flowchart TB
    subgraph onprem["On-premises"]
        DC1[Datacentre A 10.0.0.0/8]
        DC2[Datacentre B 192.168.0.0/16]
    end
    subgraph hub["Hub VNet (per env)"]
        GW[GatewaySubnet<br/>S2S VPN → ExpressRoute later]
        AF[AzureFirewallSubnet<br/>Firewall Premium: IDPS + TLS inspection]
        BAS[AzureBastionSubnet]
        SH[shared-servers<br/>DNS forwarder, utility VMs]
    end
    subgraph spoke["Spoke VNet (per env)"]
        AGW[appgw subnet<br/>App Gateway WAF v2]
        COMP[aks-nodes / cae / appsvc / workloads]
        DATA[data subnet<br/>private endpoints]
        MGMT[mgmt subnet]
    end
    DC1 <--> GW
    DC2 <--> GW
    GW <--> AF
    AGW --> COMP
    COMP --> AF
    COMP --> DATA
    SH -. DNS .-> spoke
```

Rules of the design:

1. **No public IPs** on any VM, AKS node, or PaaS resource — only App Gateway,
   API Management, Firewall, VPN Gateway and Bastion carry public IPs (all
   platform-managed). The public DNS A record points at App Gateway only.
2. **All egress** from a spoke goes to the firewall via a `0.0.0.0/0` UDR.
3. **All east-west** between spokes is blocked at the firewall (default-deny; explicit allow).
4. **Inbound internet** terminates on WAF (App Gateway / Front Door), never on a workload.
5. **No RDP/SSH from anywhere** — Azure Bastion in the hub only.

## 2. Address plan (canonical — used by all code)

Carved from `172.16.0.0/12` so it cannot collide with on-prem `10.0.0.0/8` or `192.168.0.0/16`.

| Range | Purpose |
|---|---|
| 172.16.0.0/16 | Hub VNet — **dev** |
| 172.17.0.0/16 | Hub VNet — **uat** |
| 172.18.0.0/16 | Hub VNet — **prod** |
| 172.19.0.0/16 | Spoke VNet — dev |
| 172.20.0.0/16 | Spoke VNet — uat |
| 172.21.0.0/16 | Spoke VNet — prod |
| 172.22.0.0/16 – 172.28.0.0/16 | Reserved (DR region, future landing zones) |
| 172.29.0.0/16 | AKS pod overlay — dev |
| 172.30.0.0/16 | AKS pod overlay — uat |
| 172.31.0.0/16 | AKS pod overlay — prod |
| 10.0.0.0/8, 192.168.0.0/16 | On-premises (existing — do not change) |

### Hub subnets (same layout per env; `x` = env hub third octet)

| Subnet | CIDR | Azure-required name | NSG |
|---|---|---|---|
| Firewall | x.0.0.0/26 | `AzureFirewallSubnet` (exact) | none (platform) |
| VPN/ER Gateway | x.1.0.0/27 | `GatewaySubnet` (exact) | none (platform) |
| Bastion | x.2.0.0/26 | `AzureBastionSubnet` (exact) | none (platform) |
| Shared servers | x.3.0.0/24 | `shared-servers` | `nsg-hub-shared` |

### Spoke subnets (per env; `y` = env spoke third octet)

| Subnet | CIDR | Purpose | NSG |
|---|---|---|---|
| appgw | y.0.0.0/24 | Application Gateway WAF v2 | `nsg-appgw` |
| aks-nodes | y.1.0.0/22 | AKS system + user node pools | `nsg-aks-nodes` |
| cae | y.5.0/23 | Container Apps environment (VNet injection; /23 minimum for workload profiles) | `nsg-cae` |
| appsvc | y.7.0.0/24 | App Service VNet integration | `nsg-appsvc` |
| data | y.8.0.0/24 | Private endpoints (SQL, Storage, Key Vault, Cache) | `nsg-data` |
| mgmt | y.9.0.0/24 | Rehost VMSS / management VMs | `nsg-mgmt` |
| workloads | y.10.0.0/24 | Rehost application VMSS | `nsg-workloads` |

Pod IPs (AKS Azure CNI Overlay) come from the pod-overlay range above, not from subnets.

## 3. NSG rules (baseline — deny everything not listed)

Priorities follow the Azure convention: 100–499 platform/infra, 500–999 app, 4000+ explicit denies.

### nsg-appgw

| Pri | Direction | Source | Dest | Port | Action |
|---|---|---|---|---|---|
| 100 | Inbound | Internet | Any | 443 | Allow |
| 110 | Inbound | AzureLoadBalancer | Any | 443, 80 | Allow (health probes) |
| 4096 | Inbound | Any | Any | Any | Deny |
| 100 | Outbound | Any | aks-nodes, cae, appsvc | 443, 80 | Allow |
| 4096 | Outbound | Any | Any | Any | Deny* |

### nsg-aks-nodes

| Pri | Direction | Source | Dest | Port | Action |
|---|---|---|---|---|---|
| 100 | Inbound | appgw subnet | Any | 443, 80 | Allow (ingress) |
| 110 | Inbound | AzureLoadBalancer | Any | 443, 10250, 10255 | Allow (probes, kubelet) |
| 120 | Inbound | hub shared-servers | Any | 443 | Allow (platform tooling) |
| 4096 | Inbound | Any | Any | Any | Deny |
| 100 | Outbound | Any | `VirtualNetwork` | Any | Allow (cluster east-west) |
| 110 | Outbound | Any | Internet via UDR→firewall | 80, 443, 53 | Allow |
| 4096 | Outbound | Any | Any | Any | Deny* |

### nsg-data

| Pri | Direction | Source | Dest | Port | Action |
|---|---|---|---|---|---|
| 100 | Inbound | `VirtualNetwork` | Any | 443, 1433, 3306, 5432, 6379 | Allow (workload → data) |
| 4096 | Inbound | Any | Any | Any | Deny |
| 100 | Outbound | Any | `VirtualNetwork` | Any | Allow |

### nsg-mgmt / nsg-workloads (rehost VMSS)

| Pri | Direction | Source | Dest | Port | Action |
|---|---|---|---|---|---|
| 100 | Inbound | `AzureBastion` | Any | 3389, 22 | Allow (Bastion only) |
| 110 | Inbound | hub shared-servers | Any | 3389, 22, 5985, 5986 | Allow (Ansible/management) |
| 120 | Inbound | appgw / cae / aks-nodes | Any | app ports (e.g. 8080) | Allow |
| 4096 | Inbound | Any | Any | Any | Deny |
| 100 | Outbound | Any | on-prem, Azure services via firewall | 53, 80, 443, 1433, 3306 | Allow |

\* *Egress "deny any" is applied where the platform supports it; otherwise the UDR forces traffic
to the firewall, which default-denies. Documented as defence in depth, not the primary control.*

## 4. Azure Firewall policy (Premium — IDPS + TLS inspection)

Firewall lives in the hub, one policy per environment, three rule-collection groups:

### rcg-network (network rules)

| Source | Destination | Service | Action |
|---|---|---|---|
| Spoke ranges | 168.63.129.16 (Azure DNS/metadata) | UDP 53 | Allow |
| Spoke ranges | 10.0.0.0/8, 192.168.0.0/16 | TCP 53, 80, 443, 1433, 3306, 5432, 22 | Allow (hybrid) |
| Spoke ranges | 172.16.0.0/12 (other Azure VNets) | Any | Allow (controlled east-west) |
| Spoke ranges | Internet | UDP 123 (NTP), TCP 53 | Allow |
| Any | Any | Any | Deny (implicit) |

### rcg-application (application rules — FQDN allowlist)

| FQDNs | Action | Why |
|---|---|---|
| `*.microsoft.com`, `*.windows.net`, `*.azure.com`, `*.blob.core.windows.net`, `*.vault.azure.net`, `*.data.azure.com`, `login.microsoftonline.com` | Allow | Azure platform + data plane |
| `packages.microsoft.com`, `deb.debian.org`, `archive.ubuntu.com` | Allow | OS patching |
| `github.com`, `*.githubusercontent.com`, `ghcr.io` | Allow | CI source + packages |
| `mcr.microsoft.com`, `*.docker.com`, `docker.io`, `registry-1.docker.io`, `quay.io` | Allow | Container images |
| `pypi.org`, `files.pythonhosted.org`, `nodejs.org`, `registry.npmjs.org` | Allow | App builds |
| SonarQube / artifact server FQDN (fill in) | Allow | DevSecOps tooling |
| `*` (all other FQDNs) | Deny | Default |

TLS inspection: **off by default** (certificate pinning breaks), on per-application via policy
override once an app is assessed. IDPS alert mode first, then blocking after a tuning sprint.

### rcg-dnat (inbound)

Empty by design — **no inbound DNAT**. Remote access is Azure Bastion only; application inbound
is via WAF. (If a legacy app needs a published endpoint, add a DNAT rule here and a matching
firewall IP + public IP.)

## 5. Hybrid connectivity — S2S VPN now, ExpressRoute later

| Component | dev/uat | prod |
|---|---|---|
| VPN Gateway | `VpnGw1`, active-passive | `VpnGw2`, **active-active** |
| Azure BGP ASN | 65515 (platform default) | 65515 |
| On-prem ASN (placeholder) | 65001 | 65001 |
| Local Network Gateways | 2 (primary/secondary DC) | 2 |
| Connections | 2 × IPsec | 2 × IPsec, BGP enabled |
| Shared key | Key Vault secret, injected by pipeline | same |
| DDoS Protection Standard | on hub + prod spoke | on |

**ExpressRoute upgrade path (no re-architecture):** add an ExpressRoute gateway alongside the
VPN gateway in the same `GatewaySubnet` (coexistence supported), create the circuit + peering,
advertise routes both ways. Decision trigger: sustained throughput > ~1 Gbps, or compliance
requires a private circuit. VPN stays as encrypted backup.

Route exchange: on-prem prefixes arrive by BGP and are more specific than the `0.0.0.0/0`
firewall UDR, so hybrid traffic flows to the gateway; everything else flows to the firewall.

## 6. DNS design

| Layer | Solution |
|---|---|
| Public | **Azure DNS zone** for `example.com` (fill in per env) — deployed by the `dns` module (Terraform `modules/dns`, Bicep `dns.bicep`) in the **hub** RG next to the Private Resolver; DNSSEC optional |
| Public record | A record `www.<zone>` (or apex) → App Gateway static IP, TTL **300** (lower before cutover so a rollback DNS flip is quick — docs/06 §4). Delegation: point the registrar at the zone's name servers (output `dns_name_servers`) |
| In-VNet | Azure default DNS (168.63.129.16) |
| Private PaaS names | Azure Private DNS zones (`privatelink.*`) linked to hub + spokes |
| Hybrid resolution | **Azure DNS Private Resolver** in hub: inbound endpoint for on-prem queries, forwarding ruleset sending `privatelink.*` → Azure; on-prem DNS gets conditional forwarders for the same zones |
| Cluster | CoreDNS in AKS forwards non-cluster zones via `stubDomains` to the resolver |

The public zone is the **only** name service a customer's recursive resolver
ever reaches: `example.com` → A record → App Gateway. Nothing behind the
gateway needs a public record (VMs, AKS nodes and PaaS are private — §1).
Cost: ≈ $0.90/mo per zone (docs/08 §2) — OFF in sandbox, ON elsewhere.

## 7. Ingress / egress flows

**Inbound (user → app):**

```mermaid
sequenceDiagram
    participant U as User (Internet)
    participant R as Recursive resolver
    participant FD as App GW WAF v2
    participant W as Workload (AKS/ACA/AppSvc/VMSS)
    participant D as Data (private endpoint)
    U->>R: DNS query www.example.com
    R->>FD: A record -> gateway static IP (TTL 300)
    U->>FD: HTTPS :443 (OWASP CRS, KV cert)
    FD->>FD: :80 -> 301 redirect to HTTPS
    FD->>W: HTTP :8080 to private IP (VMSS internal LB / AGIC later)
    W->>D: HTTPS/SQL over private endpoint
    D-->>W: private IP only, no public exposure
```

Implemented by the `appgateway` module (WAF_v2, zone-redundant static PIP,
Key Vault cert via user-assigned identity, `/healthz` probe) — **ON in prod**,
off in dev/uat/sandbox by cost audit (docs/08 §2). One routing owner per
gateway: platform rules by default, AGIC when `deploy_agic` is flipped
(docs/03 §2).

**Egress (app → internet / on-prem):**

```mermaid
sequenceDiagram
    participant W as Workload
    participant R as UDR 0.0.0.0/0
    participant F as Azure Firewall
    participant I as Internet
    participant O as On-prem
    W->>R: default route
    R->>F: all egress
    F->>I: FQDN allowlist (application rules)
    F->>O: RFC1918 ranges (network rules, BGP path)
    F-->>W: IDPS alert/block, logging to Log Analytics
```

## 8. Private endpoints (data subnet)

| Service | Private DNS zone |
|---|---|
| Azure SQL / SQL MI | `privatelink.database.windows.net` |
| Storage (Blob/Queue/Table/File) | `privatelink.blob.core.windows.net` etc. |
| Key Vault | `privatelink.vaultcore.azure.net` |
| Azure Cache for Redis | `privatelink.redis.cache.windows.net` |
| Container Registry | `privatelink.azurecr.io` |
| Event Hub / Service Bus | `privatelink.servicebus.windows.net` |

Public network access disabled on all of the above; firewall and NSG are then belt-and-braces.

## 9. Configuration constants (used by code)

| Key | dev | uat | prod |
|---|---|---|---|
| `location` | southeastasia | southeastasia | southeastasia |
| paired DR region | eastasia | eastasia | eastasia |
| hub CIDR | 172.16.0.0/16 | 172.17.0.0/16 | 172.18.0.0/16 |
| spoke CIDR | 172.19.0.0/16 | 172.20.0.0/16 | 172.21.0.0/16 |
| pod overlay | 172.29.0.0/16 | 172.30.0.0/16 | 172.31.0.0/16 |
| firewall SKU | Standard | Standard | Premium (IDPS) |
| tags | env, costcenter, owner, workload, dataclassification | | |

Next: compute platform detail → [03-LLD-Compute-Options.md](03-LLD-Compute-Options.md).
