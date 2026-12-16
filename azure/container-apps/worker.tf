# Azure returns a native queue rule. AzureRM cannot represent its managed identity.
resource "azapi_resource" "worker" {
  type      = "Microsoft.App/containerApps@2026-01-01"
  name      = "trace-worker"
  parent_id = azurerm_resource_group.apps.id
  location  = data.azapi_resource.environment.location
  depends_on = [
    azurerm_postgresql_flexible_server_firewall_rule.apps,
    azurerm_role_assignment.queue,
    azurerm_role_assignment.pull
  ]

  identity {
    type         = "UserAssigned"
    identity_ids = [data.azurerm_user_assigned_identity.existing["worker"].id, azurerm_user_assigned_identity.pull.id]
  }

  body = {
    properties = {
      environmentId       = data.azapi_resource.environment.id
      workloadProfileName = "Consumption"
      configuration = {
        activeRevisionsMode = "Single"
        ingress             = null
        registries = [{
          server   = split("/", var.image)[0]
          identity = azurerm_user_assigned_identity.pull.id
        }]
      }
      template = {
        terminationGracePeriodSeconds = 210
        scale = {
          # Azure returns null for the default minimum of zero.
          minReplicas     = null
          maxReplicas     = 1
          cooldownPeriod  = 60
          pollingInterval = 30
          rules = local.enabled ? [{
            name = "investigations"
            azureQueue = {
              accountName = "tracestoragedev"
              queueName   = azurerm_storage_queue.wake.name
              queueLength = 1
              identity    = data.azurerm_user_assigned_identity.existing["worker"].id
            }
          }] : []
        }
        containers = [{
          name      = "worker"
          image     = var.image
          command   = local.enabled ? ["python", "-m", "trace_app.adapters.hosted"] : local.dormant
          resources = { cpu = 0.5, memory = "1Gi" }
          env = concat(
            [{ name = "TRACE_IMAGE_DIGEST", value = local.image_digest }],
            [for name, value in local.container_env.worker : { name = name, value = value }]
          )
        }]
      }
    }
  }
}
