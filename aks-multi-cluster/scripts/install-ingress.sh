#!/usr/bin/env bash
# Installs NGINX Ingress Controller (and optionally cert-manager + Let's
# Encrypt issuers) into an AKS cluster through `az aks command invoke`.
#
# Required env:
#   AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME
# Optional env:
#   LB_MODE=internal|public      (default internal; public needs DNS_LABEL)
#   DNS_LABEL=<label>            Azure DNS label for the public LB frontend
#   TLS_ENABLED=true|false       (default false; installs cert-manager + issuers)
#   ACME_EMAIL=<email>           optional ACME contact
#   HTTP_NODEPORT/HTTPS_NODEPORT (default 30080/30443)
#   INGRESS_NGINX_CHART_VERSION  (default 4.15.1)
#   CERT_MANAGER_CHART_VERSION  (default ^1.21.0)
#
# On success writes `lb_ip=<ip>` to $GITHUB_OUTPUT (when set).
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

LB_MODE="${LB_MODE:-internal}"
DNS_LABEL="${DNS_LABEL:-}"
TLS_ENABLED="${TLS_ENABLED:-false}"
ACME_EMAIL="${ACME_EMAIL:-}"
HTTP_NODEPORT="${HTTP_NODEPORT:-30080}"
HTTPS_NODEPORT="${HTTPS_NODEPORT:-30443}"
INGRESS_NGINX_CHART_VERSION="${INGRESS_NGINX_CHART_VERSION:-4.15.1}"
CERT_MANAGER_CHART_VERSION="${CERT_MANAGER_CHART_VERSION:-^1.21.0}"

if [[ "$LB_MODE" != "internal" && "$LB_MODE" != "public" ]]; then
  echo "::error::LB_MODE must be internal or public (got '$LB_MODE')." >&2
  exit 1
fi
if [[ "$LB_MODE" == "public" && -z "$DNS_LABEL" ]]; then
  echo "::error::public LB_MODE requires DNS_LABEL." >&2
  exit 1
fi

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx >/dev/null
helm repo add jetstack https://charts.jetstack.io >/dev/null
helm repo update >/dev/null

# --- Manifests --------------------------------------------------------------

{
  cat <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: ingress-nginx
EOF
  if [[ "$TLS_ENABLED" == "true" ]]; then
    cat <<'EOF'
---
apiVersion: v1
kind: Namespace
metadata:
  name: cert-manager
EOF
  fi
} > "$workdir/namespaces.yaml"

helm_ingress_args=(
  --namespace ingress-nginx
  --version "$INGRESS_NGINX_CHART_VERSION"
  # Two controller replicas so the Azure Load Balancer actually spreads
  # across backends ("both clusters are load balanced").
  --set controller.replicaCount=2
  --set controller.admissionWebhooks.enabled=false
  --set controller.service.type=LoadBalancer
  --set controller.service.externalTrafficPolicy=Cluster
  --set "controller.service.nodePorts.http=$HTTP_NODEPORT"
  --set "controller.service.nodePorts.https=$HTTPS_NODEPORT"
)

if [[ "$LB_MODE" == "internal" ]]; then
  # Dev: private IP only — internal Standard LB, no public IP, no DNS label.
  helm_ingress_args+=(
    --set-string "controller.service.annotations.service\.beta\.kubernetes\.io/azure-load-balancer-internal=true"
  )
else
  # Prod: public IP with its own hostname (nw-mcprod.<region>.cloudapp.azure.com).
  helm_ingress_args+=(
    --set-string "controller.service.annotations.service\.beta\.kubernetes\.io/azure-dns-label-name=$DNS_LABEL"
  )
fi

helm template ingress-nginx ingress-nginx/ingress-nginx "${helm_ingress_args[@]}" > "$workdir/ingress-nginx.yaml"

if [[ "$TLS_ENABLED" == "true" ]]; then
  helm template cert-manager jetstack/cert-manager \
    --namespace cert-manager \
    --version "$CERT_MANAGER_CHART_VERSION" \
    --set crds.enabled=true \
    --set startupapicheck.enabled=false > "$workdir/cert-manager-all.yaml"

  # Split CRDs from workload manifests so CRDs can use server-side apply —
  # they exceed client-side apply's 262KB last-applied annotation limit
  # (same treatment as scripts/bootstrap-aks-ingress.sh).
  python3 - "$workdir/cert-manager-all.yaml" "$workdir/cert-manager-crds.yaml" "$workdir/cert-manager.yaml" <<'PY'
import sys

src, crds_out, core_out = sys.argv[1:4]
with open(src, "r", encoding="utf-8") as f:
    docs = f.read().split("\n---")

crds, core = [], []
for doc in docs:
    if not doc.strip():
        continue
    if "\nkind: CustomResourceDefinition" in doc or doc.lstrip().startswith("kind: CustomResourceDefinition"):
        crds.append(doc)
    else:
        core.append(doc)

with open(crds_out, "w", encoding="utf-8") as f:
    f.write("\n---\n".join(crds) + "\n")
with open(core_out, "w", encoding="utf-8") as f:
    f.write("\n---\n".join(core) + "\n")
PY

  render_issuer() {
    local name="$1"
    local server="$2"
    cat <<EOF
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: ${name}
spec:
  acme:
    server: ${server}
EOF
    if [[ -n "$ACME_EMAIL" ]]; then
      printf '    email: %s\n' "$ACME_EMAIL"
    fi
    cat <<EOF
    privateKeySecretRef:
      name: ${name}-key
    solvers:
      - http01:
          ingress:
            ingressClassName: nginx
EOF
  }

  {
    render_issuer "letsencrypt-staging" "https://acme-staging-v02.api.letsencrypt.org/directory"
    printf '\n---\n'
    render_issuer "letsencrypt-prod" "https://acme-v02.api.letsencrypt.org/directory"
  } > "$workdir/cluster-issuers.yaml"
fi

# --- Apply ------------------------------------------------------------------

echo "Applying namespaces..."
invoke_aks "kubectl apply -f namespaces.yaml" "$workdir/namespaces.yaml"

echo "Applying ingress-nginx ($INGRESS_NGINX_CHART_VERSION, $LB_MODE)..."
invoke_aks "kubectl apply -f ingress-nginx.yaml" "$workdir/ingress-nginx.yaml"

# The chart labels the Service ports appProtocol http/https, which makes the
# AKS cloud provider create HTTP/HTTPS Load Balancer probes. Those probes hit
# the controller's default backend (/ -> 404) and fail, DipAvailability stays
# 0, and the Standard LB silently drops every inbound flow. Strip appProtocol
# so the probes are plain TCP against the open nodePorts.
echo "Stripping appProtocol from the ingress Service (TCP health probes)..."
invoke_aks "kubectl patch service ingress-nginx-controller -n ingress-nginx -p '{\"spec\":{\"ports\":[{\"port\":80,\"appProtocol\":null},{\"port\":443,\"appProtocol\":null}]}}' && kubectl get service ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.ports}'"

if [[ "$TLS_ENABLED" == "true" ]]; then
  echo "Applying cert-manager CRDs ($CERT_MANAGER_CHART_VERSION)..."
  invoke_aks "kubectl apply --server-side --force-conflicts -f cert-manager-crds.yaml" "$workdir/cert-manager-crds.yaml"

  echo "Applying cert-manager..."
  invoke_aks "kubectl apply -f cert-manager.yaml" "$workdir/cert-manager.yaml"
fi

echo "Waiting for ingress-nginx rollout..."
if [[ "$TLS_ENABLED" == "true" ]]; then
  invoke_aks "kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=300s && kubectl rollout status deployment/cert-manager -n cert-manager --timeout=300s && kubectl rollout status deployment/cert-manager-cainjector -n cert-manager --timeout=300s && kubectl rollout status deployment/cert-manager-webhook -n cert-manager --timeout=300s"
else
  invoke_aks "kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=300s"
fi

if [[ "$TLS_ENABLED" == "true" ]]; then
  echo "Applying Let's Encrypt ClusterIssuers..."
  invoke_aks "kubectl apply -f cluster-issuers.yaml" "$workdir/cluster-issuers.yaml"
fi

# --- Wait for the Load Balancer frontend ------------------------------------

echo "Waiting for the $LB_MODE LoadBalancer IP..."
lb_ip=""
for attempt in $(seq 1 40); do
  if lb_ip="$(invoke_aks "kubectl get service ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].ip}'" | tr -d '[:space:]')" \
      && [[ "$lb_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "LoadBalancer IP: $lb_ip"
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
      echo "lb_ip=$lb_ip" >> "$GITHUB_OUTPUT"
    fi
    exit 0
  fi
  echo "Waiting for LoadBalancer IP (attempt $attempt/40; current: ${lb_ip:-pending})..."
  sleep 10
done

echo "::error::ingress-nginx LoadBalancer never received an IP."
invoke_aks "kubectl get service ingress-nginx-controller -n ingress-nginx -o wide; kubectl get events -n ingress-nginx --sort-by=.lastTimestamp | tail -n 20" || true
exit 1
