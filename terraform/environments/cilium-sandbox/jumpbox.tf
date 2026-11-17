# Toggle with enable_jumpbox:
#   false -> plan shows only module.jumpbox[0].* being destroyed; AKS/VNet untouched
#   true  -> the jumpbox (new public IP!) is created again
module "jumpbox" {
  count  = var.enable_jumpbox ? 1 : 0
  source = "../../modules/jumpbox"

  name                 = "jump-${local.suffix}"
  location             = azurerm_resource_group.this.location
  resource_group_name  = azurerm_resource_group.this.name
  subnet_id            = azurerm_subnet.jumpbox.id
  vm_size              = var.jumpbox_vm_size
  disk_controller_type = var.jumpbox_disk_controller_type
  admin_username       = var.jumpbox_admin_username
  ssh_public_key       = var.jumpbox_ssh_public_key
  admin_source_cidr    = var.admin_source_cidr
  tags                 = var.tags
}
