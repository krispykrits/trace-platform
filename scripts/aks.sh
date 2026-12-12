#!/usr/bin/env bash
set -euo pipefail

: "${AZURE_SUBSCRIPTION_ID:?Set AZURE_SUBSCRIPTION_ID}"
: "${AKS_RESOURCE_GROUP:?Set AKS_RESOURCE_GROUP}"
: "${AKS_NAME:?Set AKS_NAME}"

cluster=(--subscription "$AZURE_SUBSCRIPTION_ID" --resource-group "$AKS_RESOURCE_GROUP" --name "$AKS_NAME")
query='{power:powerState.code,provisioning:provisioningState}'
case "${1:-}" in
  start|stop)
    az aks "$1" "${cluster[@]}"
    ;;
  status)
    az aks show "${cluster[@]}" --query "$query" --output table
    ;;
  check)
    state=$(az aks show "${cluster[@]}" --query "$query" --output json)
    if jq -e '.power == "Stopped"' <<< "$state" >/dev/null; then
      echo 'AKS is stopped. Start the cluster and wait for it to be running before retrying deployment.' >&2
      exit 1
    fi
    if ! jq -e '.power == "Running" and .provisioning == "Succeeded"' <<< "$state" >/dev/null; then
      echo 'AKS is not ready. Check cluster power and provisioning status before retrying.' >&2
      exit 1
    fi
    ;;
  *)
    printf 'Usage: %s {start|stop|status|check}\n' "$0" >&2
    exit 2
    ;;
esac
