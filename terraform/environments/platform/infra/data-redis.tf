# Azure Managed Redis for the cart service (replaces the in-cluster Valkey).
# Entra-only: access keys disabled; the cart's ASO-managed identity gets the
# "default" access policy (an access policy assignment, not an Azure RBAC role).
resource "azurerm_managed_redis" "this" {
  count = var.enable_redis ? 1 : 0

  name                      = "amr-${local.suffix}-${local.data_name_token}"
  location                  = azurerm_resource_group.this.location
  resource_group_name       = azurerm_resource_group.this.name
  sku_name                  = var.redis_sku_name
  high_availability_enabled = false      # lab: no replica
  public_network_access     = "Disabled" # private endpoint only

  default_database {
    clustering_policy                  = "EnterpriseCluster" # single proxy endpoint; works with any client
    client_protocol                    = "Encrypted"         # TLS, port 10000
    access_keys_authentication_enabled = false               # Microsoft Entra only
  }

  tags = var.tags
}

resource "azurerm_private_endpoint" "redis" {
  count = var.enable_redis ? 1 : 0

  name                = "pe-redis-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints[0].id

  private_service_connection {
    name                           = "redis"
    private_connection_resource_id = azurerm_managed_redis.this[0].id
    subresource_names              = ["redisEnterprise"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis"
    private_dns_zone_ids = [azurerm_private_dns_zone.data["redis"].id]
  }

  tags = var.tags
}
