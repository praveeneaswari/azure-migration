#!/usr/bin/env bash
# Prod verification — waits for the Let's Encrypt certificate to land in the
# cluster, then curls the public hostname from the runner (outside Azure).
#
# Required env: AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME, HOSTNAME
# Optional env: LB_IP (from install-ingress.sh; checked when present)
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

HOSTNAME="${HOSTNAME:?HOSTNAME is required (e.g. nw-mcprod.malaysiawest.cloudapp.azure.com)}"
LB_IP="${LB_IP:-}"

echo "Waiting for the voting ingress IP and TLS certificate..."
for attempt in $(seq 1 36); do
  ingress_ip=""
  cert_bytes=""
  if result="$(az aks command invoke \
      --resource-group "$AKS_RESOURCE_GROUP" \
      --name "$AKS_CLUSTER_NAME" \
      --command "kubectl get ingress voting -n voting -o jsonpath='{.status.loadBalancer.ingress[0].ip}' && echo '|' && kubectl get secret voting-tls -n voting -o jsonpath='{.data.tls\.crt}' | wc -c" \
      --output json 2>"${TMPDIR:-/tmp}/mc-verify.err")"; then
    exit_code="$(printf '%s\n' "$result" | jq -r '.exitCode // empty' 2>/dev/null || true)"
    logs="$(printf '%s\n' "$result" | jq -r '.logs // empty' 2>/dev/null | tr -d '\r' || true)"
    if [[ "$exit_code" == "0" ]]; then
      ingress_ip="$(printf '%s\n' "$logs" | head -n 1 | cut -d'|' -f1 | tr -d '[:space:]')"
      cert_bytes="$(printf '%s\n' "$logs" | tail -n 1 | tr -d '[:space:]')"
      if [[ "$ingress_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
          && [[ "${cert_bytes:-0}" =~ ^[0-9]+$ ]] && (( cert_bytes > 0 )); then
        echo "Voting ingress IP: $ingress_ip; Let's Encrypt TLS secret populated ($cert_bytes bytes)."
        break
      fi
    fi
  else
    echo "runCommand call failed transiently: $(tail -c 300 "${TMPDIR:-/tmp}/mc-verify.err" 2>/dev/null || true)"
  fi
  if [[ "$attempt" -eq 36 ]]; then
    echo "::error::Voting ingress or TLS certificate did not become ready in time."
    invoke_aks "kubectl describe ingress voting -n voting; kubectl get events -n voting --sort-by=.lastTimestamp | tail -n 20" || true
    exit 1
  fi
  echo "Waiting for ingress IP and TLS secret (attempt $attempt/36; ip=${ingress_ip:-pending} cert=${cert_bytes:-0})..."
  sleep 10
done

echo "Verifying https://$HOSTNAME/ from the runner..."
for url in "https://$HOSTNAME/" "https://$HOSTNAME/results"; do
  for attempt in $(seq 1 24); do
    if body="$(curl --fail --silent --show-error --max-time 10 "$url")"; then
      echo "OK $url (${#body} bytes)"
      break
    fi
    if [[ "$attempt" -eq 24 ]]; then
      echo "::error::Public HTTPS check failed at $url"
      exit 1
    fi
    echo "Waiting for trusted TLS and HTTP success at $url (attempt $attempt/24)..."
    sleep 10
  done
done

echo "Prod endpoints verified end-to-end."
