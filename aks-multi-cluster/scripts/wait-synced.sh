#!/usr/bin/env bash
# Polls the Argo CD Application until it reports Synced + Healthy.
# Auto-sync is on, so image pulls happen during this wait.
#
# Required env: AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME
# Optional env: APP_NAME (default voting-app)
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

APP_NAME="${APP_NAME:-voting-app}"

for attempt in $(seq 1 40); do
  logs=""
  if logs="$(invoke_aks "kubectl -n argocd get application $APP_NAME -o jsonpath='{.status.sync.status} {.status.health.status}'" 2>/dev/null)" \
      && [[ "$logs" == "Synced Healthy" ]]; then
    echo "Application $APP_NAME is Synced and Healthy."
    exit 0
  fi
  echo "Waiting for Synced+Healthy (attempt $attempt/40; current: ${logs:-no status})..."
  sleep 15
done

echo "::error::$APP_NAME never reached Synced+Healthy."
invoke_aks "kubectl -n argocd get application $APP_NAME -o yaml; kubectl -n argocd get events --sort-by=.lastTimestamp | tail -n 30; kubectl -n voting get pods,ingress -o wide; kubectl -n voting get events --sort-by=.lastTimestamp | tail -n 30" || true
exit 1
