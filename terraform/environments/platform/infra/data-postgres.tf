# PostgreSQL Flexible Server for product-catalog and accounting (replaces the
# in-cluster astronomy-db). Private access (VNet integration), no public
# endpoint, Microsoft Entra authentication only (password auth disabled).
#
# Workload identities become PostgreSQL roles through SQL run by the Entra
# admin (pgaadauth_create_principal_with_oid); there is no ARM/ASO resource for
# that step, so it is a documented operator step (runbook).
resource "azurerm_postgresql_flexible_server" "this" {
  count = var.enable_postgres ? 1 : 0

  name                = "psql-${local.suffix}-${local.data_name_token}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  version             = var.postgres_version
  sku_name            = var.postgres_sku_name
  zone                = var.postgres_zone
  storage_mb          = 32768
  auto_grow_enabled   = false

  delegated_subnet_id           = azurerm_subnet.postgres[0].id
  private_dns_zone_id           = azurerm_private_dns_zone.data["postgres"].id
  public_network_access_enabled = false

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  backup_retention_days        = 7
  geo_redundant_backup_enabled = false

  tags = var.tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.data]

  lifecycle {
    # Azure picks a zone when none is given, and a zone can't be changed in
    # place; don't fight it on later plans.
    ignore_changes = [zone]
  }
}

resource "azurerm_postgresql_flexible_server_active_directory_administrator" "operator" {
  count = var.enable_postgres ? 1 : 0

  server_name         = azurerm_postgresql_flexible_server.this[0].name
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = local.operator_object_id
  principal_name      = var.postgres_entra_admin_upn
  principal_type      = "User"
}

resource "azurerm_postgresql_flexible_server_database" "astronomy" {
  count = var.enable_postgres ? 1 : 0

  name      = "astronomy_db" # the name the shop's schema and services use
  server_id = azurerm_postgresql_flexible_server.this[0].id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# The shop's schema script creates the pg_stat_statements extension, which
# Flexible Server only allows when listed here.
resource "azurerm_postgresql_flexible_server_configuration" "extensions" {
  count = var.enable_postgres ? 1 : 0

  name      = "azure.extensions"
  server_id = azurerm_postgresql_flexible_server.this[0].id
  value     = "PG_STAT_STATEMENTS"
}
