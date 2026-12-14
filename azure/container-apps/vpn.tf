variable "vpn_audience" {
  description = "Azure VPN Client audience. Use a dedicated Entra app ID if access cannot be restricted on the Microsoft application."
  type        = string
  default     = "c632b3df-fb67-4d84-bdcf-b95ad541b5c8"
}

data "azurerm_client_config" "current" {}

resource "azurerm_subnet" "gateway" {
  name                 = "GatewaySubnet"
  resource_group_name  = azurerm_resource_group.apps.name
  virtual_network_name = azurerm_virtual_network.trace.name
  address_prefixes     = ["10.90.0.96/27"]
}

resource "azurerm_public_ip" "vpn" {
  name                = "pip-trace-vpn-dev-wus3"
  resource_group_name = azurerm_resource_group.apps.name
  location            = azurerm_resource_group.apps.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
}

resource "azurerm_virtual_network_gateway" "vpn" {
  name                = "vgw-trace-dev-wus3"
  resource_group_name = azurerm_resource_group.apps.name
  location            = azurerm_resource_group.apps.location
  type                = "Vpn"
  vpn_type            = "RouteBased"
  sku                 = "VpnGw1AZ"
  generation          = "Generation1"

  ip_configuration {
    name                          = "gateway"
    public_ip_address_id          = azurerm_public_ip.vpn.id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.gateway.id
  }

  vpn_client_configuration {
    address_space        = ["172.28.240.0/24"]
    vpn_client_protocols = ["OpenVPN"]
    vpn_auth_types       = ["AAD"]
    aad_tenant           = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}"
    aad_issuer           = "https://sts.windows.net/${data.azurerm_client_config.current.tenant_id}/"
    aad_audience         = var.vpn_audience
  }
}
