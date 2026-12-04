# Toggle with enable_bastion:
#   false -> plan shows only module.bastion[0].* being destroyed (host, public
#            IP, NSG, rules, subnet association); AKS, VNet and the subnet stay
#   true  -> Bastion is created again (several minutes; new public IP, which
#            doesn't matter: clients find it through ARM, not by IP)
module "bastion" {
  count  = var.enable_bastion ? 1 : 0
  source = "../../../modules/bastion"

  name                = "bas-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.bastion.id
  scale_units         = var.bastion_scale_units
  tags                = var.tags
}
