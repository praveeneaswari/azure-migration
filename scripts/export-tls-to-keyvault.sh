#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Export the cluster's Let's Encrypt TLS secrets to Key Vault as
# base64-encoded, password-less PFX files — the exact format Application
# Gateway expects for a key_vault_secret_id (a plain text secret would fail
# gateway creation with an unreadable certificate error).
#
#   k8s secret (cert-manager)  ->  openssl PFX (no password)  ->  KV secret
#
# Usage:
#   scripts/export-tls-to-keyvault.sh [--require-all]
#
#   --require-all   fail if ANY secret could not be exported (default: warn,
#                   so a deploy that has not created the voting app yet still
#                   succeeds — the edge pipeline re-runs this and requires all)
#
# Environment (defaults suit the sandbox cluster):
#   AKS_RESOURCE_GROUP  default rg-nw-sandbox-spoke
#   AKS_CLUSTER_NAME    default aks-nw-sandbox
#   KEY_VAULT_NAME      default kv-nw-sandbox-233b11
# ---------------------------------------------------------------------------
set -euo pipefail

REQUIRE_ALL=false
[[ "${1:-}" == "--require-all" ]] && REQUIRE_ALL=true

RG="${AKS_RESOURCE_GROUP:-rg-nw-sandbox-spoke}"
CLUSTER="${AKS_CLUSTER_NAME:-aks-nw-sandbox}"
VAULT="${KEY_VAULT_NAME:-kv-nw-sandbox-233b11}"

# namespace:kubernetes-secret:key-vault-secret
SECRETS=(
  "app:sample-app-tls:tls-nw-staging-app"
  "voting:voting-tls:tls-nw-voting"
)

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

# Reads one TLS secret from the cluster (kubectl only exists behind
# `az aks command invoke` — the API server is private) and writes the PFX.
export_one() {
  local ns="$1" secret="$2" kv_name="$3"
  local attempt json

  for attempt in $(seq 1 12); do
    json="$(az aks command invoke \
      --resource-group "$RG" \
      --name "$CLUSTER" \
      --command "kubectl -n $ns get secret $secret -o json" \
      --output json 2>/dev/null | jq -r '.logs // empty')" || json=""

    if printf '%s' "$json" | jq -e '.data["tls.crt"] and .data["tls.key"]' >/dev/null 2>&1; then
      # strip jq's trailing newline before decoding: some base64 builds reject
      # anything after the final quantum ("invalid input")
      printf '%s' "$json" | jq -r '.data["tls.crt"]' | tr -d '\r\n' | base64 -d > "$workdir/tls.crt"
      printf '%s' "$json" | jq -r '.data["tls.key"]' | tr -d '\r\n' | base64 -d > "$workdir/tls.key"

      # password-less PFX: App Gateway cannot prompt for an import password
      openssl pkcs12 -export \
        -out "$workdir/$kv_name.pfx" \
        -inkey "$workdir/tls.key" \
        -in "$workdir/tls.crt" \
        -passout pass:

      # Single-line base64 by hand: `--file --encoding base64` MIME-wraps the
      # value (a newline every 76 chars), which Application Gateway may reject.
      pfx_b64="$(base64 < "$workdir/$kv_name.pfx" | tr -d '\r\n')"
      az keyvault secret set \
        --vault-name "$VAULT" \
        --name "$kv_name" \
        --value "$pfx_b64" \
        --content-type "application/x-pkcs12" \
        --query name -o tsv
      echo ""
      echo "Exported $ns/$secret -> kv/$kv_name (${#pfx_b64} base64 chars, $(wc -c < "$workdir/$kv_name.pfx") byte PFX)."
      return 0
    fi

    echo "$ns/$secret not readable yet (attempt $attempt/12)..."
    sleep 10
  done

  return 1
}

failed=0
for entry in "${SECRETS[@]}"; do
  IFS=':' read -r ns secret kv_name <<< "$entry"
  if ! export_one "$ns" "$secret" "$kv_name"; then
    echo "::error::Could not export $ns/$secret to Key Vault secret '$kv_name'."
    failed=1
  fi
done

if [[ "$failed" -ne 0 ]]; then
  if [[ "$REQUIRE_ALL" == "true" ]]; then
    exit 1
  fi
  echo "::warning::Some TLS secrets are missing from Key Vault (app not deployed yet?). The edge pipeline requires them all."
fi

echo "Key Vault '$VAULT' now holds: $(az keyvault secret list --vault-name "$VAULT" --query "[].name" -o tsv | tr '\n' ' ')"
