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

# Retail DI owns the environment and its diagnostic setting. TRACE only reads them.
data "azurerm_client_config" "current" {}

data "azapi_resource" "environment" {
  type      = "Microsoft.App/managedEnvironments@2026-07-01"
  name      = "rdi-dev-f5ea75-worker-env"
  parent_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/rg-rdi-dev-ncus"
  response_export_values = [
    "properties.environmentMode", "properties.workloadProfiles", "properties.provisioningState",
    "properties.publicNetworkAccess", "properties.vnetConfiguration.internal", "properties.appLogsConfiguration.destination"
  ]

  lifecycle {
    postcondition {
      condition = (
        replace(lower(self.location), " ", "") == "northcentralus" &&
        self.output.properties.provisioningState == "Succeeded" &&
        self.output.properties.environmentMode == "WorkloadProfiles" &&
        self.output.properties.publicNetworkAccess == "Enabled" &&
        try(self.output.properties.vnetConfiguration.internal, false) != true &&
        self.output.properties.appLogsConfiguration.destination == "azure-monitor" &&
        anytrue([for profile in self.output.properties.workloadProfiles :
          profile.name == "Consumption" && profile.workloadProfileType == "Consumption"
        ])
      )
      error_message = "Check the shared North Central US environment, external access, Azure Monitor and Consumption profile before deploying TRACE."
    }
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
  for_each = {
    api    = azurerm_container_app.api.id
    worker = azapi_resource.worker.id
  }
  scope                = each.value
  role_definition_name = "Container Apps Contributor"
  principal_id         = data.azurerm_user_assigned_identity.existing["deployer"].principal_id
}

resource "azurerm_role_assignment" "join" {
  scope                = data.azapi_resource.environment.id
  role_definition_name = "Container Apps Contributor"
  principal_id         = data.azurerm_user_assigned_identity.existing["deployer"].principal_id
}
