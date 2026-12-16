variable "workstation_ip" {
  type        = string
  sensitive   = true
  description = "One public workstation IPv4 address, without a prefix."
  validation {
    condition     = can(cidrnetmask("${var.workstation_ip}/32")) && var.workstation_ip != "0.0.0.0"
    error_message = "Supply one IPv4 address, without CIDR notation."
  }
}

variable "postgres_egress_ips" {
  type        = set(string)
  default     = []
  description = "Reviewed union of the actual apps' outbound IPv4 addresses. Empty keeps both apps dormant."
  validation {
    condition     = alltrue([for ip in var.postgres_egress_ips : can(cidrnetmask("${ip}/32")) && ip != "0.0.0.0"])
    error_message = "Each PostgreSQL rule must allow one app IP. Never allow all Azure services."
  }
}

resource "azurerm_postgresql_flexible_server_firewall_rule" "apps" {
  for_each         = var.postgres_egress_ips
  name             = "trace-aca-${replace(each.key, ".", "-")}"
  server_id        = data.azurerm_resources.shared["postgres"].resources[0].id
  start_ip_address = each.key
  end_ip_address   = each.key
}

resource "azurerm_storage_queue" "wake" {
  name               = "trace-worker-wake"
  storage_account_id = data.azurerm_resources.shared["storage"].resources[0].id
}

resource "azurerm_role_assignment" "queue" {
  for_each = {
    "Storage Queue Data Message Sender"    = "api"
    "Storage Queue Data Message Processor" = "worker"
    "Storage Queue Data Reader"            = "worker"
  }
  scope                = azurerm_storage_queue.wake.id
  role_definition_name = each.key
  principal_id         = data.azurerm_user_assigned_identity.existing[each.value].principal_id
}

output "postgres_egress_ips" {
  value = sort(distinct(concat(
    tolist(azurerm_container_app.api.outbound_ip_addresses),
    tolist(azapi_resource.worker.output.properties.outboundIpAddresses)
  )))
}

output "api_host" {
  value = try(azurerm_container_app.api.ingress[0].fqdn, null)
}
