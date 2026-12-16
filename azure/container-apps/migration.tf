# Preserve the API and transfer the existing worker to AzAPI in the same plan.
moved {
  from = azurerm_container_app.trace["api"]
  to   = azurerm_container_app.api
}

removed {
  from = azurerm_container_app.trace
  lifecycle {
    destroy = false
  }
}

variable "adopt_existing_worker" {
  type        = bool
  default     = false
  description = "Enable once when migrating an existing AzureRM worker. Review the import and require zero Azure resource changes."
}

import {
  for_each = var.adopt_existing_worker ? toset(["trace-worker"]) : toset([])
  to       = azapi_resource.worker
  id       = "${azurerm_resource_group.apps.id}/providers/Microsoft.App/containerApps/${each.key}?api-version=2026-01-01"
}
