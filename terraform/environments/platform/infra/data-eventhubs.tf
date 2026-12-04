# Event Hubs Standard with the Apache Kafka endpoint (replaces the in-cluster
# Kafka). Kafka needs Standard or higher; Standard also supports private
# endpoints. SAS/local auth disabled: Microsoft Entra only (OAUTHBEARER).
resource "azurerm_eventhub_namespace" "this" {
  count = var.enable_eventhubs ? 1 : 0

  name                          = "evhns-${local.suffix}-${local.data_name_token}"
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  sku                           = "Standard"
  capacity                      = 1
  local_authentication_enabled  = false
  public_network_access_enabled = false
  minimum_tls_version           = "1.2"
  tags                          = var.tags
}

# The Kafka topic is an event hub.
resource "azurerm_eventhub" "orders" {
  count = var.enable_eventhubs ? 1 : 0

  name              = "orders"
  namespace_id      = azurerm_eventhub_namespace.this[0].id
  partition_count   = 2
  message_retention = 1
}

# Kafka consumer groups must exist as Event Hubs consumer groups.
resource "azurerm_eventhub_consumer_group" "consumers" {
  for_each = var.enable_eventhubs ? toset(["accounting", "fraud-detection"]) : toset([])

  name                = each.value
  namespace_name      = azurerm_eventhub_namespace.this[0].name
  eventhub_name       = azurerm_eventhub.orders[0].name
  resource_group_name = azurerm_resource_group.this.name
}

resource "azurerm_private_endpoint" "eventhubs" {
  count = var.enable_eventhubs ? 1 : 0

  name                = "pe-evhns-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints[0].id

  private_service_connection {
    name                           = "eventhubs"
    private_connection_resource_id = azurerm_eventhub_namespace.this[0].id
    subresource_names              = ["namespace"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "eventhubs"
    private_dns_zone_ids = [azurerm_private_dns_zone.data["eventhubs"].id]
  }

  tags = var.tags
}
