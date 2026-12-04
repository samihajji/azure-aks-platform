# Private networking for the managed data services.
#
# - PostgreSQL Flexible Server: private access (VNet integration) in a
#   delegated subnet, no public endpoint, its own private DNS zone.
# - Managed Redis and Event Hubs: public network access disabled, reached
#   through private endpoints; the standard privatelink zones resolve the
#   services' normal hostnames to private IPs inside the VNet.
# Pods reach them from the overlay through the node (Cilium masquerades pod
# egress to the node IP).

locals {
  data_any        = var.enable_redis || var.enable_postgres || var.enable_eventhubs
  data_pe_needed  = var.enable_redis || var.enable_eventhubs
  data_name_token = substr(md5(azurerm_resource_group.this.id), 0, 6) # global DNS names must be unique
}

resource "azurerm_subnet" "postgres" {
  count = var.enable_postgres ? 1 : 0

  name                 = "snet-postgres"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.postgres_subnet_prefix]

  delegation {
    name = "postgres-flexible"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "private_endpoints" {
  count = local.data_pe_needed ? 1 : 0

  name                 = "snet-private-endpoints"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.private_endpoints_subnet_prefix]
}

# Zone names from Microsoft Learn ("Azure Private Endpoint private DNS zone
# values"; PostgreSQL: must end with .postgres.database.azure.com).
locals {
  private_dns_zones = merge(
    var.enable_redis ? { redis = "privatelink.redis.azure.net" } : {},
    var.enable_eventhubs ? { eventhubs = "privatelink.servicebus.windows.net" } : {},
    var.enable_postgres ? { postgres = "${local.suffix}.private.postgres.database.azure.com" } : {},
  )
}

resource "azurerm_private_dns_zone" "data" {
  for_each = local.private_dns_zones

  name                = each.value
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "data" {
  for_each = local.private_dns_zones

  name                 = "link-${each.key}-${local.suffix}"
  private_dns_zone_id  = azurerm_private_dns_zone.data[each.key].id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}
