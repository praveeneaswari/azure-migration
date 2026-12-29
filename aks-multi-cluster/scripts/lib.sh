# Shared helpers for the aks-multi-cluster scripts. Source this file; it
# defines invoke_aks, the single kubectl access path for both clusters.
#
# `az aks command invoke` fails transiently on this subscription
# ("Operation returned an invalid status 'OK'" while the helper pod races
# for CPU), so every call is retried here instead of at each call site.
#
# Usage:
#   invoke_aks "kubectl get pods"                 # logs -> stdout, rc -> return
#   invoke_aks "kubectl apply -f x.yaml" x.yaml   # ships a file with --file
#   logs="$(invoke_aks "kubectl get pods")"       # capture stdout

AKS_RESOURCE_GROUP="${AKS_RESOURCE_GROUP:?AKS_RESOURCE_GROUP is required}"
AKS_CLUSTER_NAME="${AKS_CLUSTER_NAME:?AKS_CLUSTER_NAME is required}"

invoke_aks() {
  local cmd="$1"
  local file_arg="${2:-}"
  local attempt result exit_code err_file
  err_file="$(mktemp)"

  for attempt in $(seq 1 5); do
    if [[ -n "$file_arg" ]]; then
      local base_name
      base_name="$(basename "$file_arg")"
      cp "$file_arg" "./$base_name"
      if ! result="$(az aks command invoke \
          --resource-group "$AKS_RESOURCE_GROUP" \
          --name "$AKS_CLUSTER_NAME" \
          --command "$cmd" \
          --file "$base_name" \
          --output json 2>"$err_file")"; then
        rm -f "./$base_name"
        echo "invoke transport failure (attempt $attempt/5): $(tail -c 300 "$err_file" 2>/dev/null || true)" >&2
        sleep 15
        continue
      fi
      rm -f "./$base_name"
    else
      if ! result="$(az aks command invoke \
          --resource-group "$AKS_RESOURCE_GROUP" \
          --name "$AKS_CLUSTER_NAME" \
          --command "$cmd" \
          --output json 2>"$err_file")"; then
        echo "invoke transport failure (attempt $attempt/5): $(tail -c 300 "$err_file" 2>/dev/null || true)" >&2
        sleep 15
        continue
      fi
    fi

    exit_code="$(printf '%s\n' "$result" | jq -r '.exitCode // empty' 2>/dev/null || true)"
    if [[ ! "$exit_code" =~ ^[0-9]+$ ]]; then
      echo "invoke returned no valid exit code (attempt $attempt/5): $(printf '%s' "$result" | head -c 300)" >&2
      sleep 15
      continue
    fi

    rm -f "$err_file"
    printf '%s\n' "$result" | jq -r '.logs // empty'
    if [[ "$exit_code" -ne 0 ]]; then
      echo "command failed in-cluster with exit code $exit_code: $cmd" >&2
    fi
    return "$exit_code"
  done

  rm -f "$err_file"
  echo "::error::az aks command invoke kept failing after 5 attempts." >&2
  return 1
}
