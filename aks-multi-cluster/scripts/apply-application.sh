#!/usr/bin/env bash
# Applies an Argo CD Application CR into the cluster.
# Required env: AKS_RESOURCE_GROUP, AKS_CLUSTER_NAME, APPLICATION_FILE
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

APPLICATION_FILE="${APPLICATION_FILE:?APPLICATION_FILE is required}"
[[ -f "$APPLICATION_FILE" ]] || { echo "::error::$APPLICATION_FILE not found." >&2; exit 1; }

echo "Applying Application CR from $APPLICATION_FILE..."
invoke_aks "kubectl apply -f $(basename "$APPLICATION_FILE")" "$APPLICATION_FILE"
