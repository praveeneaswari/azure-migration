#!/usr/bin/env bash
# Bootstraps NGINX Ingress Controller and cert-manager (Let's Encrypt) on the
# private AKS cluster via `az aks command invoke`.
set -euo pipefail

AKS_RESOURCE_GROUP="${AKS_RESOURCE_GROUP:-rg-nw-sandbox-spoke}"
AKS_CLUSTER_NAME="${AKS_CLUSTER_NAME:-aks-nw-sandbox}"
DNS_LABEL="${DNS_LABEL:-nw-staging-app}"
HTTP_NODEPORT="${HTTP_NODEPORT:-30080}"
HTTPS_NODEPORT="${HTTPS_NODEPORT:-30443}"
# Second LoadBalancer Service (same controller pods) that gives the voting
# app its own public IP + hostname and its own Let's Encrypt certificate.
VOTING_DNS_LABEL="${VOTING_DNS_LABEL:-nw-voting}"
VOTING_HTTP_NODEPORT="${VOTING_HTTP_NODEPORT:-30081}"
VOTING_HTTPS_NODEPORT="${VOTING_HTTPS_NODEPORT:-30444}"
ACME_EMAIL="${ACME_EMAIL:-}"
INGRESS_NGINX_CHART_VERSION="${INGRESS_NGINX_CHART_VERSION:-4.15.1}"
CERT_MANAGER_CHART_VERSION="${CERT_MANAGER_CHART_VERSION:-^1.21.0}"

invoke_aks() {
  local cmd="$1"
  local file_arg="${2:-}"
  local result exit_code

  if [[ -n "$file_arg" ]]; then
    local base_name
    base_name="$(basename "$file_arg")"
    cp "$file_arg" "./$base_name"
    result="$(az aks command invoke \
      --resource-group "$AKS_RESOURCE_GROUP" \
      --name "$AKS_CLUSTER_NAME" \
      --command "$cmd" \
      --file "$base_name" \
      --output json)"
    rm -f "./$base_name"
  else
    result="$(az aks command invoke \
      --resource-group "$AKS_RESOURCE_GROUP" \
      --name "$AKS_CLUSTER_NAME" \
      --command "$cmd" \
      --output json)"
  fi

  printf '%s\n' "$result" | jq -r '.logs // empty'
  exit_code="$(printf '%s\n' "$result" | jq -r '.exitCode // empty')"
  if [[ ! "$exit_code" =~ ^[0-9]+$ ]]; then
    echo "::error::AKS command returned no valid exit code." >&2
    exit 1
  fi
  if [[ "$exit_code" -ne 0 ]]; then
    echo "::error::AKS command failed with exit code $exit_code: $cmd" >&2
    exit "$exit_code"
  fi
}

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx >/dev/null
helm repo add jetstack https://charts.jetstack.io >/dev/null
helm repo update >/dev/null

cat > "$workdir/namespaces.yaml" <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: app
  labels:
    app.kubernetes.io/part-of: sample-app
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
---
apiVersion: v1
kind: Namespace
metadata:
  name: ingress-nginx
---
apiVersion: v1
kind: Namespace
metadata:
  name: cert-manager
EOF

helm_ingress_args=(
  --namespace ingress-nginx
  --version "$INGRESS_NGINX_CHART_VERSION"
  --set controller.replicaCount=1
  --set controller.admissionWebhooks.enabled=false
  --set controller.service.type=LoadBalancer
  --set controller.service.externalTrafficPolicy=Cluster
  --set "controller.service.nodePorts.http=$HTTP_NODEPORT"
  --set "controller.service.nodePorts.https=$HTTPS_NODEPORT"
  # PUBLIC for the bootstrap phase: Let's Encrypt HTTP-01 needs a public
  # path and the DNS labels before the edge exists (the edge workflow is
  # chained after Argo CD). The App Gateway edge workflow flips both
  # Services back to internal — releasing these labels and their public
  # IPs — before it creates the gateways: the subscription allows only 3
  # public IPs per region (AKS outbound SNAT + the two gateway frontends),
  # so the WAF ends up as the only public entry point.
  --set-string "controller.service.annotations.service\.beta\.kubernetes\.io/azure-dns-label-name=$DNS_LABEL"
)
helm template ingress-nginx ingress-nginx/ingress-nginx "${helm_ingress_args[@]}" > "$workdir/ingress-nginx.yaml"

helm template cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --version "$CERT_MANAGER_CHART_VERSION" \
  --set crds.enabled=true \
  --set startupapicheck.enabled=false > "$workdir/cert-manager-all.yaml"

# Split CRDs from workload manifests so CRDs can use server-side apply (they
# exceed client-side apply's 262KB last-applied-configuration annotation limit).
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

echo "Applying namespaces..."
invoke_aks "kubectl apply -f namespaces.yaml" "$workdir/namespaces.yaml"

echo "Applying ingress-nginx ($INGRESS_NGINX_CHART_VERSION)..."
invoke_aks "kubectl apply -f ingress-nginx.yaml" "$workdir/ingress-nginx.yaml"

# The chart labels the Service ports appProtocol http/https, which makes the
# AKS cloud provider create HTTP/HTTPS Load Balancer probes. Those probes hit
# the controller's default backend (/ → 404) and fail, DipAvailability stays
# 0, and the Standard LB silently drops every inbound internet flow. Strip
# appProtocol so the probes are plain TCP against the open nodePorts.
echo "Stripping appProtocol from the ingress Service (TCP health probes)..."
invoke_aks "kubectl patch service ingress-nginx-controller -n ingress-nginx -p '{\"spec\":{\"ports\":[{\"port\":80,\"appProtocol\":null},{\"port\":443,\"appProtocol\":null}]}}' && kubectl get service ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.ports}'"

# Second LoadBalancer Service fronting the SAME controller pods, so each app
# keeps its own hostname and certificate while host-based routing dispatches
# on the shared controller. PUBLIC with its own DNS label during the
# bootstrap phase (Let's Encrypt HTTP-01 for nw-voting); the edge workflow
# flips it to internal before the gateways take the public IPs. No
# appProtocol (TCP probes) — same rationale as above.
cat > "$workdir/ingress-voting-lb.yaml" <<EOF
apiVersion: v1
kind: Service
metadata:
  name: ingress-nginx-controller-voting
  namespace: ingress-nginx
  labels:
    app.kubernetes.io/name: ingress-nginx
    app.kubernetes.io/instance: ingress-nginx
    app.kubernetes.io/component: controller
  annotations:
    service.beta.kubernetes.io/azure-dns-label-name: "${VOTING_DNS_LABEL}"
EOF
cat >> "$workdir/ingress-voting-lb.yaml" <<EOF
spec:
  type: LoadBalancer
  externalTrafficPolicy: Cluster
  selector:
    app.kubernetes.io/name: ingress-nginx
    app.kubernetes.io/instance: ingress-nginx
    app.kubernetes.io/component: controller
  ports:
    - name: http
      port: 80
      protocol: TCP
      targetPort: http
      nodePort: ${VOTING_HTTP_NODEPORT}
    - name: https
      port: 443
      protocol: TCP
      targetPort: https
      nodePort: ${VOTING_HTTPS_NODEPORT}
EOF

echo "Applying voting-app ingress LoadBalancer (public DNS label ${VOTING_DNS_LABEL} for the bootstrap phase; flipped to internal by the edge workflow; ports ${VOTING_HTTP_NODEPORT}/${VOTING_HTTPS_NODEPORT})..."
invoke_aks "kubectl apply -f ingress-voting-lb.yaml" "$workdir/ingress-voting-lb.yaml"

echo "Applying cert-manager CRDs ($CERT_MANAGER_CHART_VERSION)..."
invoke_aks "kubectl apply --server-side --force-conflicts -f cert-manager-crds.yaml" "$workdir/cert-manager-crds.yaml"

echo "Applying cert-manager..."
invoke_aks "kubectl apply -f cert-manager.yaml" "$workdir/cert-manager.yaml"

echo "Waiting for ingress-nginx and cert-manager rollouts..."
invoke_aks "kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s && kubectl rollout status deployment/cert-manager -n cert-manager --timeout=180s && kubectl rollout status deployment/cert-manager-cainjector -n cert-manager --timeout=180s && kubectl rollout status deployment/cert-manager-webhook -n cert-manager --timeout=180s"

echo "Applying Let's Encrypt ClusterIssuers..."
invoke_aks "kubectl apply -f cluster-issuers.yaml" "$workdir/cluster-issuers.yaml"

echo "Waiting for both LoadBalancer IPs (sample app + voting app)..."
for attempt in $(seq 1 30); do
  result="$(az aks command invoke \
    --resource-group "$AKS_RESOURCE_GROUP" \
    --name "$AKS_CLUSTER_NAME" \
    --command "kubectl get service ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].ip}' && echo && kubectl get service ingress-nginx-controller-voting -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].ip}'" \
    --output json)"
  exit_code="$(printf '%s\n' "$result" | jq -r '.exitCode // empty')"
  logs="$(printf '%s\n' "$result" | jq -r '.logs // empty' | tr -d '\r')"
  if [[ "$exit_code" == "0" ]]; then
    # The remote command prints "<ip-a>\n<ip-b>" (echo separates the lines).
    app_ip="$(printf '%s\n' "$logs" | head -n 1 | tr -d '[:space:]')"
    voting_ip="$(printf '%s\n' "$logs" | tail -n 1 | tr -d '[:space:]')"
    if [[ "$app_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$voting_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "Sample-app ingress LoadBalancer IP: $app_ip"
      echo "Voting-app ingress LoadBalancer IP:  $voting_ip"
      exit 0
    fi
  fi
  echo "Waiting for LoadBalancer IPs (attempt $attempt/30; current: ${app_ip:-pending}/${voting_ip:-pending})..."
  sleep 10
done

echo "::error::Timed out waiting for both ingress-nginx public LoadBalancer IPs." >&2
invoke_aks "kubectl describe service ingress-nginx-controller -n ingress-nginx; kubectl describe service ingress-nginx-controller-voting -n ingress-nginx"
exit 1
