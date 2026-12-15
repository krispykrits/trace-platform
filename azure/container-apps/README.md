# TRACE on Azure Container Apps

The API and worker run in North Central US on the shared Consumption profile with no dedicated nodes, VPN gateway, NAT gateway or private endpoint. The API uses 0.25 vCPU and 0.5 GiB, the worker 0.5 vCPU and 1 GiB. Each scales from zero to one. Cold starts and the worker's 30-second scale check add latency. Storage operations, logs, data transfer, the existing database, registry and authorized model calls can still cost money.

## Plan before cutover

Retail DI owns `rdi-dev-f5ea75-worker-env` in `rg-rdi-dev-ncus`. TRACE reads this Workload Profiles environment and uses the existing Azure Monitor routing to `rdi-dev-f5ea75-logs`. Keep the environment and its diagnostics out of TRACE state as managed resources. The Express environment cannot run the queue scaler. Coordinate changes or retirement with Retail DI.

The workloads share networking, potentially outbound addresses, and a log destination. Workspace readers may see TRACE logs. Keep logs redacted and filter by app name. Confirm the existing console and system log routes, workspace access and ingestion limits before activation. Shared egress makes Entra and PostgreSQL grants essential.

Keep the existing TRACE group and pull identity in West US 3. Use Terraform 1.17 with the committed lock file, the intended Azure CLI subscription and the existing `container-apps-dev.tfstate` key in the `tfstate` container. Follow the [backend setup](../registry/README.md). Keep all settings, plans and state private.

Supply `image` as a reviewed ACR digest, `workstation_ip` as one public IPv4 address without a prefix, and `runtime` as the nine non-secret values in [main.tf](main.tf). Copy only those fields from the current deployment. Use the Entra API registration for the audience. The platform sets the runtime identity separately. Never supply passwords, tokens, API keys or the whole Kubernetes secret.

```sh
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
terraform init -lockfile=readonly -backend-config=backend.dev.hcl
terraform validate
terraform plan -out=discovery.tfplan
terraform show discovery.tfplan
```

1. **Discovery.** Keep `postgres_egress_ips` empty. Both apps use a dormant command with no ingress or scaling trigger. Verify the existing group, pull identity, queue and four grants stay unchanged. Expect two TRACE apps and three Container Apps Contributor assignments for the deployer, one on each TRACE app and one on the shared environment for read and join. Reject changes to Retail DI workloads, environment configuration or logging. Only apply a separately approved saved plan. Leave the existing host serving.
2. **Activation.** After discovery, compare `terraform output -json postgres_egress_ips` to both apps' `properties.outboundIpAddresses`. Stop if empty or inconsistent. Set the verified union as `postgres_egress_ips` in the private inputs. Check for overlap with existing firewall rules. Use the reviewed TRACE digest and set `worker_mode = "evidence-only"` for the first smoke test. Review a new plan. Expect one PostgreSQL rule per address, one HTTPS allow rule for the workstation, and a worker with no ingress. Never open PostgreSQL to all Azure services.
3. **Switch.** Hold the deployment approval and pause submissions. Confirm no queued or running jobs, reconcile uncertain attempts, record the old digest and scale the old deployments to zero. Apply only the approved activation plan. If the rollout fails, restore the old deployment before resuming submissions. Do not run both workers against the same queue during cutover.
4. **Verify.** From the approved workstation check [health, authorization, job and report access](https://github.com/krispykrits/TRACE/blob/main/docs/operations.md). Confirm another source IP is denied. Verify a cold start, a duplicate submission, cancellation, redacted console logs and both apps returning to zero. Check the real egress addresses again. Before approving Azure mode verify the source, pricing, budget and current period. A live inference needs separate approval.

## Release and rollback

Keep `AZURE_DEPLOY_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_SUBSCRIPTION_ID` in GitHub. The [development workflow](../../.github/workflows/deploy.yml) checks both active configurations and deploys a single approved image digest to worker then API. It checks revision readiness. Verify the data path from the workstation. A CI runner has no ingress exception. For every later Terraform plan set `image` to the actual release and retain the authorized IP inputs. Review changes to outbound addresses and replace stale firewall entries.

If promotion fails, pause submissions and redeploy the last compatible Container Apps digest to both apps. During migration, stop both new apps, wait for active attempts to drain and verify the database before restoring the previous replicas and client using [the previous platform revision](https://github.com/krispykrits/trace-platform/tree/dd243603c38d9fc9593912da9584c6632d2c50fe). Preserve all evidence, reservations and unknown outcomes.

After acceptance, obtain approval to stop the old cluster to reduce compute charges. Retire the old [federation](../worker-identity) and [deployer access](../deployer-identity) only after rollback closes. Review cluster deletion, remaining IPs, disks, log rules, monitoring and old firewall entries separately. **Keep the AKS resource group.** It contains all three reused identities. Never delete the group as a shortcut.
