data "azurerm_client_config" "current" {}

locals {
  # Short region code for names, e.g. swedencentral -> sdc.
  region_code = lookup({ swedencentral = "sdc", northeurope = "neu", westeurope = "weu", italynorth = "itn" }, var.location, var.location)
  suffix      = "${var.name}-${local.region_code}"

  operator_object_id = coalesce(var.operator_object_id, data.azurerm_client_config.current.object_id)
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

# AKS nodes and the API server's private endpoint. No subnet NSG: node-to-node
# VXLAN (UDP 8472) and WireGuard (UDP 51871) rely on the default intra-VNet
# allow rules, and AKS manages its own NSG on the node NICs.
resource "azurerm_subnet" "aks_nodes" {
  name                 = "snet-aks-nodes"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.aks_nodes_subnet_prefix]
}

# Name and minimum size are fixed by Azure. Owned here (not by the bastion
# module) so the address plan stays in one place and the subnet survives
# enable_bastion = false.
resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.bastion_subnet_prefix]
}

# The data-service subnets live in data-network.tf (created by the enable_* toggles):
#   snet-postgres           10.50.2.0/28  delegated to Microsoft.DBforPostgreSQL/flexibleServers
#   snet-private-endpoints  10.50.3.0/27
