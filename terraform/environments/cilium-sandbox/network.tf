data "azurerm_client_config" "current" {}

locals {
  # Short region code for names, e.g. swedencentral -> sdc.
  region_code = lookup({ swedencentral = "sdc", northeurope = "neu", westeurope = "weu", italynorth = "itn" }, var.location, var.location)
  suffix      = "${var.name}-${local.region_code}"
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.suffix}"
  location = var.location
  tags     = var.tags
}

resource "azurerm_virtual_network" "this" {
  name                = "vnet-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = var.vnet_address_space
  tags                = var.tags
}

# AKS node subnet. No NSG here: AKS doesn't manage subnet NSGs, and an NSG
# would need rules for node-to-node and tunnel (VXLAN/Geneve) traffic that we
# want to study first, not filter.
resource "azurerm_subnet" "aks_nodes" {
  name                 = "snet-aks-nodes"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.aks_nodes_subnet_prefix]
}

# Dedicated jumpbox subnet. The jumpbox module puts its NSG on the NIC.
resource "azurerm_subnet" "jumpbox" {
  name                 = "snet-jumpbox"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.jumpbox_subnet_prefix]
}
