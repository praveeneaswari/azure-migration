#!/usr/bin/env bash
# Installs a pinned Argo CD into an AKS cluster through `az aks command
# invoke` and registers this (public) repository so Applications can sync.
#
# Required env: AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME
# Optional env: ARGOCD_VERSION (default v3.6.7), ARGOCD_GITHUB_TOKEN
#
# No UI ingress and no cmd-params patch on purpose: this environment drives
# everything through Application CRs, not the web console.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ARGOCD_VERSION="${ARGOCD_VERSION:-v3.6.7}"
REPO_URL="https://github.com/praveeneaswari/azure-migration.git"

# manifests/install.yaml creates no Namespace object and carries no namespace
# metadata on its objects (they land in whatever namespace kubectl is pointed
# at), so create argocd first and apply with -n argocd. Its CRDs exceed
# client-side apply's 262KB last-applied annotation limit — server-side apply,
# same treatment as the cert-manager CRDs in install-ingress.sh.
echo "Installing Argo CD $ARGOCD_VERSION..."
invoke_aks "kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - && kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml"

echo "Waiting for the Argo CD control plane..."
invoke_aks "kubectl rollout status deployment/argocd-server -n argocd --timeout=300s && kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=300s && kubectl wait --for=condition=Established crd/applications.argoproj.io --timeout=60s"

# The repository is public, so Argo CD can clone it anonymously. A token is
# only registered when it is present AND actually works — a stale PAT in the
# GitHub secret must not shadow the anonymous path with bad credentials.
if [[ -n "${ARGOCD_GITHUB_TOKEN:-}" ]] \
    && GIT_TERMINAL_PROMPT=0 git ls-remote \
      "https://x-access-token:${ARGOCD_GITHUB_TOKEN}@github.com/praveeneaswari/azure-migration.git" HEAD >/dev/null 2>&1; then
  echo "Registering repository credentials..."
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' EXIT
  cat > "$workdir/argocd-repo-secret.yaml" <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: argocd-repo-azure-migration
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: ${REPO_URL}
  username: x-access-token
  password: "${ARGOCD_GITHUB_TOKEN}"
EOF
  invoke_aks "kubectl apply -f argocd-repo-secret.yaml" "$workdir/argocd-repo-secret.yaml"
else
  echo "No usable repository token — relying on anonymous clone (public repository)."
fi

echo "Argo CD $ARGOCD_VERSION is ready."
