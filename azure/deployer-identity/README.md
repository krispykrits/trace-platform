# TRACE deployment identity

The GitHub `development` environment uses the existing OIDC subject and `deployer_client_id` output. The [Container Apps configuration](../container-apps) grants access to the two apps and their environment. Continue using the deployer state key and existing inputs.

Keep the default during rollback. Review the moved addresses in a saved plan. After the rollback window, set `retire_aks_access = true` permanently in the private inputs and verify that only the cluster user and namespace writer assignments are removed. Keep the identity and GitHub federation.
