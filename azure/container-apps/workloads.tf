locals {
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
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.trace,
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
    for_each = each.key == "api" ? [1] : []
    content {
      # VNet clients reach the private environment load balancer. No public endpoint.
      external_enabled           = true
      allow_insecure_connections = false
      target_port                = 8000
      traffic_weight {
        latest_revision = true
        percentage      = 100
      }
    }
  }

  template {
    min_replicas                     = each.key == "worker" ? 1 : 0
    max_replicas                     = 1
    termination_grace_period_seconds = each.key == "worker" ? 210 : 30

    container {
      name    = each.key
      image   = var.image
      cpu     = 0.5
      memory  = "1Gi"
      command = each.key == "worker" ? ["python", "-m", "trace_app.adapters.hosted"] : null

      env {
        name  = "TRACE_IMAGE_DIGEST"
        value = split("@", var.image)[1]
      }
      dynamic "env" {
        for_each = merge(each.value, {
          AZURE_CLIENT_ID     = data.azurerm_user_assigned_identity.existing[each.key].client_id
          SSL_CERT_FILE       = local.ca_bundle
          TRACE_POSTGRES_AUTH = "entra"
          TRACE_POSTGRES_DSN  = "host=psql-trace-dev-ccentral.postgres.database.azure.com dbname=trace_dev user=${data.azurerm_user_assigned_identity.existing[each.key].name} sslmode=verify-full sslrootcert=${local.ca_bundle}"
          TRACE_SOURCE_ID     = var.runtime.TRACE_SOURCE_ID
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "startup_probe" {
        for_each = each.key == "api" ? [1] : []
        content {
          transport               = "HTTP"
          port                    = 8000
          path                    = "/healthz"
          interval_seconds        = 5
          failure_count_threshold = 24
        }
      }
      dynamic "readiness_probe" {
        for_each = each.key == "api" ? [1] : []
        content {
          transport = "HTTP"
          port      = 8000
          path      = "/healthz"
        }
      }
      dynamic "liveness_probe" {
        for_each = each.key == "api" ? [1] : []
        content {
          transport        = "HTTP"
          port             = 8000
          path             = "/healthz"
          interval_seconds = 30
        }
      }
    }
  }

  # The release workflow updates these two values in the same revision after bootstrap.
  lifecycle {
    ignore_changes = [template[0].container[0].image, template[0].container[0].env[0].value]
  }
}
