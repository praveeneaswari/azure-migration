#!/usr/bin/env bash
# Dev verification — the dev Load Balancer has a private IP, so the check
# runs FROM INSIDE the cluster: a throwaway curl pod hits the internal IP
# and must get HTTP 200 from the vote front-end.
#
# Required env: AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME, LB_IP
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

LB_IP="${LB_IP:?LB_IP is required (output of install-ingress.sh)}"
[[ "$LB_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::LB_IP '$LB_IP' is not an IP address." >&2; exit 1; }

echo "Verifying http://$LB_IP/ from inside the cluster..."
for attempt in $(seq 1 12); do
  code=""
  if out="$(invoke_aks "kubectl run mc-verify --rm -i --restart=Never --image=curlimages/curl:8.8.0 -- curl -sS -o /dev/null -w 'HTTP_CODE:%{http_code}' --max-time 10 http://$LB_IP/" 2>/dev/null)" \
      && code="$(printf '%s' "$out" | grep -oE 'HTTP_CODE:[0-9]{3}' | head -n 1 | cut -d: -f2 || true)" \
      && [[ "$code" == "200" ]]; then
    echo "Dev endpoint answered HTTP 200 through the internal Load Balancer ($LB_IP)."
    exit 0
  fi
  echo "Waiting for HTTP 200 from http://$LB_IP/ (attempt $attempt/12; last: ${code:-none})..."
  sleep 10
done

echo "::error::Dev endpoint never answered HTTP 200."
invoke_aks "kubectl get service ingress-nginx-controller -n ingress-nginx -o wide; kubectl -n voting get pods -o wide; kubectl -n voting get ingress -o wide; kubectl -n voting get events --sort-by=.lastTimestamp | tail -n 20" || true
exit 1
