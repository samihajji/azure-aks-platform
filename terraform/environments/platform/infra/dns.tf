# Public zone for the registered domain. Terraform owns the zone; ExternalDNS
# (record sets for Gateway routes) and cert-manager (ACME DNS-01 TXT records)
# manage records inside it with their own Workload ID identities.
#
# Delegation is done once at the registrar: replace its name servers with the
# four in output dns_name_servers. Azure assigns name servers per zone
# instance, so destroying and recreating the zone means updating the registrar
# again.
resource "azurerm_dns_zone" "this" {
  name                = var.dns_zone_name
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}
