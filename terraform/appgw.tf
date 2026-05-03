# Application Gateway v2 — the L7 entrypoint AGIC reconciles into.
# The placeholder listener/rule/backend below are required because azurerm_application_gateway
# enforces a minimal valid config at create time. AGIC overwrites these with rules
# derived from the Ingress objects in the cluster — do not maintain them by hand.

locals {
  appgw_frontend_ip_name = "appgw-feip"
  appgw_frontend_port    = "appgw-feport-80"
  appgw_listener_name    = "appgw-listener-http"
  appgw_backend_pool     = "appgw-bepool-default"
  appgw_backend_settings = "appgw-besettings-default"
  appgw_routing_rule     = "appgw-rule-default"
  appgw_gateway_ip       = "appgw-gw-ip"
}

resource "azurerm_application_gateway" "main" {
  name                = "${var.project}-appgw"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = var.tags

  sku {
    name     = var.appgw_sku_name
    tier     = var.appgw_sku_name
    capacity = var.appgw_capacity
  }

  gateway_ip_configuration {
    name      = local.appgw_gateway_ip
    subnet_id = azurerm_subnet.appgw.id
  }

  frontend_ip_configuration {
    name                 = local.appgw_frontend_ip_name
    public_ip_address_id = azurerm_public_ip.appgw.id
  }

  frontend_port {
    name = local.appgw_frontend_port
    port = 80
  }

  http_listener {
    name                           = local.appgw_listener_name
    frontend_ip_configuration_name = local.appgw_frontend_ip_name
    frontend_port_name             = local.appgw_frontend_port
    protocol                       = "Http"
  }

  backend_address_pool {
    name = local.appgw_backend_pool
  }

  backend_http_settings {
    name                  = local.appgw_backend_settings
    cookie_based_affinity = "Disabled"
    port                  = 80
    protocol              = "Http"
    request_timeout       = 30
  }

  request_routing_rule {
    name                       = local.appgw_routing_rule
    rule_type                  = "Basic"
    http_listener_name          = local.appgw_listener_name
    backend_address_pool_name  = local.appgw_backend_pool
    backend_http_settings_name = local.appgw_backend_settings
    priority                   = 100
  }

  # AGIC mutates listeners / rules / backend pools / probes. Ignore those keys
  # so Terraform does not fight the controller on every plan.
  lifecycle {
    ignore_changes = [
      backend_address_pool,
      backend_http_settings,
      http_listener,
      probe,
      request_routing_rule,
      url_path_map,
      ssl_certificate,
      redirect_configuration,
      tags,
    ]
  }
}
