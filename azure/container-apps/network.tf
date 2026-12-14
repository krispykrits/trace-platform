resource "azurerm_virtual_network" "trace" {
  name                = "vnet-trace-dev-wus3"
  resource_group_name = azurerm_resource_group.apps.name
  location            = azurerm_resource_group.apps.location
  address_space       = ["10.90.0.0/24"]
}

resource "azurerm_subnet" "apps" {
  name                 = "apps"
  resource_group_name  = azurerm_resource_group.apps.name
  virtual_network_name = azurerm_virtual_network.trace.name
  address_prefixes     = ["10.90.0.0/26"]

  delegation {
    name = "container-apps"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "endpoints" {
  name                 = "endpoints"
  resource_group_name  = azurerm_resource_group.apps.name
  virtual_network_name = azurerm_virtual_network.trace.name
  address_prefixes     = ["10.90.0.64/27"]
}

resource "azurerm_private_dns_zone" "trace" {
  for_each = {
    apps     = azurerm_container_app_environment.trace.default_domain
    postgres = "privatelink.postgres.database.azure.com"
  }
  name                = each.value
  resource_group_name = azurerm_resource_group.apps.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "trace" {
  for_each              = azurerm_private_dns_zone.trace
  name                  = "trace-dev"
  resource_group_name   = azurerm_resource_group.apps.name
  private_dns_zone_name = each.value.name
  virtual_network_id    = azurerm_virtual_network.trace.id
}

resource "azurerm_private_dns_a_record" "apps" {
  name                = "*"
  resource_group_name = azurerm_resource_group.apps.name
  zone_name           = azurerm_private_dns_zone.trace["apps"].name
  ttl                 = 60
  records             = [azurerm_container_app_environment.trace.static_ip_address]
}

resource "azurerm_private_endpoint" "postgres" {
  name                = "pe-trace-postgres-dev-wus3"
  resource_group_name = azurerm_resource_group.apps.name
  location            = azurerm_resource_group.apps.location
  subnet_id           = azurerm_subnet.endpoints.id

  private_service_connection {
    name                           = "trace-postgres"
    private_connection_resource_id = data.azurerm_resources.shared["postgres"].resources[0].id
    subresource_names              = ["postgresqlServer"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "postgres"
    private_dns_zone_ids = [azurerm_private_dns_zone.trace["postgres"].id]
  }
}
