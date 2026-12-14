locals {
  enabled   = length(var.postgres_egress_ips) > 0
  ca_bundle = "/etc/ssl/certs/ca-certificates.crt"
  environments = {
    api = {
      TRACE_ENTRA_TENANT_ID       = var.runtime.TRACE_ENTRA_TENANT_ID
      TRACE_ENTRA_API_CLIENT_ID   = var.runtime.TRACE_ENTRA_API_CLIENT_ID
      TRACE_ENTRA_DELEGATED_SCOPE = var.runtime.TRACE_ENTRA_DELEGATED_SCOPE
    }
    worker = {
      TRACE_WORKER_MODE            = var.worker_mode
      AZURE_OPENAI_AUTH_METHOD     = "entra"
      AZURE_OPENAI_BASE_URL        = var.runtime.AZURE_OPENAI_BASE_URL
      AZURE_OPENAI_DEPLOYMENT      = var.runtime.AZURE_OPENAI_DEPLOYMENT
      AZURE_OPENAI_MODEL_ID        = var.runtime.AZURE_OPENAI_MODEL_ID
      AZURE_OPENAI_MODEL_VERSION   = var.runtime.AZURE_OPENAI_MODEL_VERSION
      AZURE_OPENAI_DEPLOYMENT_TYPE = var.runtime.AZURE_OPENAI_DEPLOYMENT_TYPE
    }
  }
}

resource "azurerm_container_app" "trace" {
  for_each                     = local.environments
  name                         = "trace-${each.key}"
  resource_group_name          = azurerm_resource_group.apps.name
  container_app_environment_id = azurerm_container_app_environment.trace.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  depends_on = [
    azurerm_postgresql_flexible_server_firewall_rule.apps,
    azurerm_role_assignment.queue,
    azurerm_role_assignment.pull
  ]

  identity {
    type         = "UserAssigned"
    identity_ids = [data.azurerm_user_assigned_identity.existing[each.key].id, azurerm_user_assigned_identity.pull.id]
  }
  registry {
    server   = split("/", var.image)[0]
    identity = azurerm_user_assigned_identity.pull.id
  }

  dynamic "ingress" {
    for_each = local.enabled && each.key == "api" ? [1] : []
    content {
      external_enabled           = true
      allow_insecure_connections = false
      target_port                = 8000
      ip_security_restriction {
        name             = "workstation"
        action           = "Allow"
        ip_address_range = "${var.workstation_ip}/32"
      }
      traffic_weight {
        latest_revision = true
        percentage      = 100
      }
    }
  }

  template {
    min_replicas                     = 0
    max_replicas                     = 1
    termination_grace_period_seconds = each.key == "worker" ? 210 : 30

    cooldown_period_in_seconds  = 60
    polling_interval_in_seconds = 30

    dynamic "custom_scale_rule" {
      for_each = local.enabled && each.key == "worker" ? [1] : []
      content {
        name             = "investigations"
        custom_rule_type = "azure-queue"
        identity_id      = data.azurerm_user_assigned_identity.existing["worker"].id
        metadata = {
          accountName = "tracestoragedev"
          queueName   = azurerm_storage_queue.wake.name
          queueLength = "1"
        }
      }
    }

    container {
      name   = each.key
      image  = var.image
      cpu    = each.key == "api" ? 0.25 : 0.5
      memory = each.key == "api" ? "0.5Gi" : "1Gi"
      # Discover actual egress before granting database access or accepting work.
      command = !local.enabled ? ["python", "-c", "import time; time.sleep(3600)"] : (
        each.key == "worker" ? ["python", "-m", "trace_app.adapters.hosted"] : null
      )

      env {
        name  = "TRACE_IMAGE_DIGEST"
        value = split("@", var.image)[1]
      }
      dynamic "env" {
        for_each = merge(each.value, {
          AZURE_CLIENT_ID      = data.azurerm_user_assigned_identity.existing[each.key].client_id
          SSL_CERT_FILE        = local.ca_bundle
          TRACE_POSTGRES_AUTH  = "entra"
          TRACE_POSTGRES_DSN   = "host=psql-trace-dev-ccentral.postgres.database.azure.com dbname=trace_dev user=${data.azurerm_user_assigned_identity.existing[each.key].name} sslmode=verify-full sslrootcert=${local.ca_bundle}"
          TRACE_WAKE_QUEUE_URL = azurerm_storage_queue.wake.url
          TRACE_SOURCE_ID      = var.runtime.TRACE_SOURCE_ID
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "startup_probe" {
        for_each = local.enabled && each.key == "api" ? [1] : []
        content {
          transport               = "HTTP"
          port                    = 8000
          path                    = "/healthz"
          interval_seconds        = 5
          failure_count_threshold = 24
        }
      }
      dynamic "readiness_probe" {
        for_each = local.enabled && each.key == "api" ? [1] : []
        content {
          transport = "HTTP"
          port      = 8000
          path      = "/healthz"
        }
      }
      dynamic "liveness_probe" {
        for_each = local.enabled && each.key == "api" ? [1] : []
        content {
          transport        = "HTTP"
          port             = 8000
          path             = "/healthz"
          interval_seconds = 30
        }
      }
    }
  }
}
