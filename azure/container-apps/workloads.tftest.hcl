mock_provider "azapi" {}

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { subscription_id = "00000000-0000-0000-0000-000000000001" }
  }
  mock_data "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/example/providers/Microsoft.ManagedIdentity/userAssignedIdentities/example"
      principal_id = "00000000-0000-0000-0000-000000000002"
    }
  }
}

override_data {
  target = data.azurerm_resources.shared["postgres"]
  values = {
    resources = [{ id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/example/providers/Microsoft.DBforPostgreSQL/flexibleServers/example" }]
  }
}

override_data {
  target = data.azurerm_resources.shared["storage"]
  values = {
    resources = [{ id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/example/providers/Microsoft.Storage/storageAccounts/example" }]
  }
}

override_data {
  target = data.azapi_resource.environment
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-rdi-dev-ncus/providers/Microsoft.App/managedEnvironments/rdi-dev-f5ea75-worker-env"
    location = "northcentralus"
    output = {
      properties = {
        provisioningState    = "Succeeded"
        environmentMode      = "WorkloadProfiles"
        publicNetworkAccess  = "Enabled"
        appLogsConfiguration = { destination = "azure-monitor" }
        workloadProfiles     = [{ name = "Consumption", workloadProfileType = "Consumption" }]
      }
    }
  }
}

override_data {
  target = data.azurerm_resources.shared["registry"]
  values = {
    resources = [{ id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/example/providers/Microsoft.ContainerRegistry/registries/example" }]
  }
}

variables {
  image          = "traceregistrydev-fvc2cwgtdhd3hned.azurecr.io/trace@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  workstation_ip = "192.0.2.2"
  runtime = {
    TRACE_SOURCE_ID              = "test"
    TRACE_ENTRA_TENANT_ID        = "tenant"
    TRACE_ENTRA_API_CLIENT_ID    = "audience"
    TRACE_ENTRA_DELEGATED_SCOPE  = "access_as_user"
    AZURE_OPENAI_BASE_URL        = "https://example.openai.azure.com/openai/v1"
    AZURE_OPENAI_DEPLOYMENT      = "test"
    AZURE_OPENAI_MODEL_ID        = "test"
    AZURE_OPENAI_MODEL_VERSION   = "1"
    AZURE_OPENAI_DEPLOYMENT_TYPE = "GlobalStandard"
  }
}

run "discovery" {
  command = plan
  assert {
    condition = (
      data.azapi_resource.environment.name == "rdi-dev-f5ea75-worker-env" &&
      endswith(data.azapi_resource.environment.parent_id, "/resourceGroups/rg-rdi-dev-ncus") &&
      azurerm_role_assignment.join.scope == data.azapi_resource.environment.id &&
      azurerm_container_app.api.container_app_environment_id == data.azapi_resource.environment.id &&
      azurerm_container_app.api.resource_group_name == "rg-trace-apps-dev-wus3" &&
      azurerm_container_app.api.workload_profile_name == "Consumption" &&
      azapi_resource.worker.body.properties.environmentId == data.azapi_resource.environment.id &&
      azapi_resource.worker.body.properties.workloadProfileName == "Consumption"
    )
    error_message = "Both TRACE apps must use the shared Consumption environment."
  }
  assert {
    condition = (
      length(azurerm_container_app.api.ingress) == 0 &&
      azurerm_container_app.api.template[0].container[0].command[1] == "-c" &&
      azurerm_container_app.api.template[0].min_replicas == 0 &&
      azapi_resource.worker.body.properties.configuration.ingress == null &&
      azapi_resource.worker.body.properties.template.containers[0].command[1] == "-c" &&
      coalesce(azapi_resource.worker.body.properties.template.scale.minReplicas, 0) == 0 &&
      length(azapi_resource.worker.body.properties.template.scale.rules) == 0
    )
    error_message = "Discovery must leave both workloads dormant."
  }
}

run "activation" {
  command = plan
  variables {
    postgres_egress_ips = ["192.0.2.3"]
  }
  assert {
    condition = (
      azurerm_container_app.api.template[0].min_replicas == 0 &&
      azurerm_container_app.api.template[0].max_replicas == 1 &&
      azurerm_container_app.api.template[0].container[0].image == var.image &&
      coalesce(azapi_resource.worker.body.properties.template.scale.minReplicas, 0) == 0 &&
      azapi_resource.worker.body.properties.template.scale.maxReplicas == 1 &&
      azapi_resource.worker.body.properties.template.containers[0].image == var.image
    )
    error_message = "Both workloads must scale to zero and share a digest."
  }
  assert {
    condition = (
      one(azurerm_container_app.api.ingress[0].ip_security_restriction).ip_address_range == "192.0.2.2/32" &&
      one(azurerm_container_app.api.ingress[0].ip_security_restriction).action == "Allow" &&
      !azurerm_container_app.api.ingress[0].allow_insecure_connections &&
      azapi_resource.worker.body.properties.configuration.ingress == null &&
      azapi_resource.worker.body.properties.template.terminationGracePeriodSeconds == 210
    )
    error_message = "Restrict HTTPS to the workstation and keep the worker private."
  }
  assert {
    condition = one(azapi_resource.worker.body.properties.template.scale.rules).azureQueue == {
      accountName = "tracestoragedev"
      queueName   = "trace-worker-wake"
      queueLength = 1
      identity    = data.azurerm_user_assigned_identity.existing["worker"].id
    }
    error_message = "Use the native queue rule with the worker identity and a one-message threshold."
  }
}

run "deny_broad_access" {
  command = plan
  variables {
    workstation_ip      = "0.0.0.0/0"
    postgres_egress_ips = ["0.0.0.0"]
  }
  expect_failures = [var.workstation_ip, var.postgres_egress_ips]
}

run "reject_express" {
  command = plan
  override_data {
    target = data.azapi_resource.environment
    values = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-rdi-dev-ncus/providers/Microsoft.App/managedEnvironments/rdi-dev-f5ea75-env"
      location = "northcentralus"
      output = {
        properties = {
          provisioningState    = "Succeeded"
          environmentMode      = "Express"
          publicNetworkAccess  = "Enabled"
          appLogsConfiguration = { destination = "azure-monitor" }
          workloadProfiles     = []
        }
      }
    }
  }
  expect_failures = [data.azapi_resource.environment]
}
