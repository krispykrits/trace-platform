#!/usr/bin/env bash
set -euo pipefail

: "${TRACE_IMAGE:?Set TRACE_IMAGE to the approved digest}"
[[ "$TRACE_IMAGE" =~ ^traceregistrydev-fvc2cwgtdhd3hned\.azurecr\.io/trace@sha256:[a-f0-9]{64}$ ]] || exit 2
group=rg-trace-apps-dev-wus3
digest=${TRACE_IMAGE#*@}
subscription=$(az account show --query id -o tsv)
environment="/subscriptions/$subscription/resourceGroups/rg-rdi-dev-ncus/providers/Microsoft.App/managedEnvironments/rdi-dev-f5ea75-worker-env"
worker_identity="/subscriptions/$subscription/resourceGroups/rg-trace-aks-dev-wus3/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-trace-worker-dev-wus3"

# Verify both apps before changing either. Discovery has no ingress or scale rules.
for name in trace-api trace-worker; do
  az containerapp show -g "$group" -n "$name" -o json |
    jq -e --arg name "$name" --arg environment "$environment" --arg worker_identity "$worker_identity" '
      .properties as $p |
      (($p.environmentId // $p.managedEnvironmentId | ascii_downcase) == ($environment | ascii_downcase)) and
      $p.workloadProfileName == "Consumption" and
      $p.configuration.activeRevisionsMode == "Single" and
      ($p.template.scale.minReplicas | . == null or . == 0) and
      $p.template.scale.maxReplicas == 1 and
      ($p.template.containers | length) == 1 and
      $p.template.containers[0].name == ($name | ltrimstr("trace-")) and
      any($p.template.containers[0].env[]; .name == "TRACE_WAKE_QUEUE_URL" and (.value | endswith("/trace-worker-wake"))) and
      if $name == "trace-api" then
        $p.configuration.ingress as $i |
        $i.external and ($i.allowInsecure | not) and $i.targetPort == 8000 and
        ($i.ipSecurityRestrictions | length) == 1 and
        $i.ipSecurityRestrictions[0].action == "Allow" and
        ($i.ipSecurityRestrictions[0].ipAddressRange | endswith("/32"))
      else
        $p.configuration.ingress == null and
        $p.template.containers[0].command == ["python", "-m", "trace_app.adapters.hosted"] and
        $p.template.terminationGracePeriodSeconds >= 210 and
        # Azure can return the custom azure-queue scaler as a native azureQueue rule.
        any($p.template.scale.rules[]?;
          (.azureQueue // (.custom | select(.type == "azure-queue") | .metadata + {identity})) |
          .queueName == "trace-worker-wake" and .accountName == "tracestoragedev" and
          (.queueLength | tostring) == "1" and
          ((.identity // "") | ascii_downcase) == ($worker_identity | ascii_downcase))
      end' >/dev/null || { echo "Check the active Terraform configuration for $name." >&2; exit 1; }
done

for name in trace-worker trace-api; do
  az containerapp update -g "$group" -n "$name" --image "$TRACE_IMAGE" \
    --set-env-vars "TRACE_IMAGE_DIGEST=$digest" --output none
  for attempt in {1..60}; do
    if az containerapp show -g "$group" -n "$name" -o json |
      jq -e --arg image "$TRACE_IMAGE" --arg digest "$digest" '
        .properties |
        .provisioningState == "Succeeded" and
        .latestRevisionName != null and .latestRevisionName == .latestReadyRevisionName and
        .template.containers[0].image == $image and
        any(.template.containers[0].env[]; .name == "TRACE_IMAGE_DIGEST" and .value == $digest)' >/dev/null; then
      echo "$name ready at $digest"
      break
    fi
    if (( attempt == 60 )); then
      echo "$name did not become ready. Check both revisions before rollback." >&2
      exit 1
    fi
    sleep 5
  done
done
