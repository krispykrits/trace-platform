terraform {
  required_version = ">= 1.17.0, < 2.0.0"
  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = "= 2.13.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "= 5.12.0"
    }
  }
  backend "azurerm" {
    use_azuread_auth = true
    use_cli          = true
  }
}

provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
}

provider "azapi" {
  enable_preflight           = true
  skip_provider_registration = true
}

variable "image" {
  type        = string
  description = "Approved release at bootstrap. Use the current release digest for subsequent plans."
  validation {
    condition     = can(regex("^traceregistrydev-fvc2cwgtdhd3hned[.]azurecr[.]io/trace@sha256:[a-f0-9]{64}$", var.image))
    error_message = "Expected an immutable TRACE image from the development registry."
  }
}

variable "runtime" {
  description = "Non-secret deployment settings. No passwords, API keys or access tokens."
  type = object({
    TRACE_SOURCE_ID              = string
    TRACE_ENTRA_TENANT_ID        = string
    TRACE_ENTRA_API_CLIENT_ID    = string
    TRACE_ENTRA_DELEGATED_SCOPE  = string
    AZURE_OPENAI_BASE_URL        = string
    AZURE_OPENAI_DEPLOYMENT      = string
    AZURE_OPENAI_MODEL_ID        = string
    AZURE_OPENAI_MODEL_VERSION   = string
    AZURE_OPENAI_DEPLOYMENT_TYPE = string
  })
  validation {
    condition     = alltrue([for value in var.runtime : trimspace(value) != ""])
    error_message = "Provide the current source, Entra and model configuration."
  }
}

variable "worker_mode" {
  type    = string
  default = "azure"
  validation {
    condition     = contains(["azure", "evidence-only"], var.worker_mode)
    error_message = "Select azure or evidence-only."
  }
}

resource "azurerm_resource_group" "apps" {
  name     = "rg-trace-apps-dev-wus3"
  location = "westus3"
}

# Read existing resource IDs without importing databases, registry credentials or workspace keys.
data "azurerm_resources" "shared" {
  for_each = {
    registry = ["rg-trace-platform-dev-ncus", "traceregistrydev", "Microsoft.ContainerRegistry/registries"]
    storage  = ["rg-trace-storage-dev-ncus", "tracestoragedev", "Microsoft.Storage/storageAccounts"]
    logs     = ["rg-trace-platform-dev-ncus", "log-trace-dev-wus3", "Microsoft.OperationalInsights/workspaces"]
    postgres = ["rg-trace-psql-dev-ccentral", "psql-trace-dev-ccentral", "Microsoft.DBforPostgreSQL/flexibleServers"]
  }
  resource_group_name = each.value[0]
  name                = each.value[1]
  type                = each.value[2]
}

data "azurerm_user_assigned_identity" "existing" {
  for_each            = toset(["api", "worker", "deployer"])
  name                = "id-trace-${each.key}-dev-wus3"
  resource_group_name = "rg-trace-aks-dev-wus3"
}

# AzureRM 5.12 cannot select environmentMode. Express lacks the queue scaler.
resource "azapi_resource" "trace" {
  type      = "Microsoft.App/managedEnvironments@2026-07-01"
  name      = "cae-trace-dev-wus3"
  parent_id = azurerm_resource_group.apps.id
  location  = azurerm_resource_group.apps.location

  # This API version is newer than the schema bundled with AzAPI 2.13.
  schema_validation_enabled = false
  body = {
    properties = {
      environmentMode      = "WorkloadProfiles"
      appLogsConfiguration = { destination = "azure-monitor" }
      workloadProfiles     = [{ name = "Consumption", workloadProfileType = "Consumption" }]
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "trace" {
  name                           = "trace-runtime"
  target_resource_id             = azapi_resource.trace.id
  log_analytics_workspace_id     = data.azurerm_resources.shared["logs"].resources[0].id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "ContainerAppConsoleLogs"
  }
  enabled_log {
    category = "ContainerAppSystemLogs"
  }
}

resource "azurerm_user_assigned_identity" "pull" {
  name                = "id-trace-pull-dev-wus3"
  resource_group_name = azurerm_resource_group.apps.name
  location            = azurerm_resource_group.apps.location
}

resource "azurerm_role_assignment" "pull" {
  scope                            = data.azurerm_resources.shared["registry"].resources[0].id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_user_assigned_identity.pull.principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "release" {
  for_each             = azurerm_container_app.trace
  scope                = each.value.id
  role_definition_name = "Container Apps Contributor"
  principal_id         = data.azurerm_user_assigned_identity.existing["deployer"].principal_id
}

resource "azurerm_role_assignment" "join" {
  scope                = azapi_resource.trace.id
  role_definition_name = "Container Apps Contributor"
  principal_id         = data.azurerm_user_assigned_identity.existing["deployer"].principal_id
}
