# TRACE runtime identities

The [Container Apps configuration](../container-apps) attaches these existing identities directly. Preserve their principal IDs, PostgreSQL roles and worker-only Foundry access. Continue using the worker identity state key and existing inputs.

The default keeps both AKS federated credentials for rollback. Review the moved addresses in a saved plan. Only after rollback closes, set `retire_aks_access = true` permanently in the private inputs. Expect only those two federated credentials to be removed. Reject any plan that replaces a managed identity.
