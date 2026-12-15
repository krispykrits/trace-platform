mock_provider "azapi" {}

mock_provider "azurerm" {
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
  target = data.azurerm_resources.shared["logs"]
  values = {
    resources = [{ id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/example/providers/Microsoft.OperationalInsights/workspaces/example" }]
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
      azapi_resource.trace.body.properties.environmentMode == "WorkloadProfiles" &&
      one(azapi_resource.trace.body.properties.workloadProfiles).workloadProfileType == "Consumption" &&
      azapi_resource.trace.body.properties.appLogsConfiguration.destination == "azure-monitor"
    )
    error_message = "TRACE needs a separate Workload Profiles environment with only Consumption and Azure Monitor."
  }
  assert {
    condition = alltrue([for app in azurerm_container_app.trace :
      length(app.ingress) == 0 && length(app.template[0].custom_scale_rule) == 0 &&
      app.template[0].min_replicas == 0 && app.template[0].container[0].command[1] == "-c"
    ])
    error_message = "Discovery must leave both workloads dormant."
  }
}

run "activation" {
  command = plan
  variables {
    postgres_egress_ips = ["192.0.2.3"]
  }
  assert {
    condition = alltrue([for app in azurerm_container_app.trace :
      app.template[0].min_replicas == 0 && app.template[0].max_replicas == 1 &&
      app.template[0].container[0].image == var.image
    ])
    error_message = "Both workloads must scale to zero and share a digest."
  }
  assert {
    condition = (
      one(azurerm_container_app.trace["api"].ingress[0].ip_security_restriction).ip_address_range == "192.0.2.2/32" &&
      one(azurerm_container_app.trace["api"].ingress[0].ip_security_restriction).action == "Allow" &&
      !azurerm_container_app.trace["api"].ingress[0].allow_insecure_connections &&
      length(azurerm_container_app.trace["worker"].ingress) == 0 &&
      one(azurerm_container_app.trace["worker"].template[0].custom_scale_rule).custom_rule_type == "azure-queue" &&
      azurerm_container_app.trace["worker"].template[0].termination_grace_period_seconds == 210
    )
    error_message = "Restrict HTTPS to the workstation and keep the worker queue-driven."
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
