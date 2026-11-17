# Reusable SSH jumpbox (lab mode).
#
# Owns: Standard static Public IP, NSG + one inbound SSH rule, NIC, NIC↔NSG
# association, and a Linux VM with SSH-key-only authentication.
# Does NOT own: provider configuration, resource group, VNet or subnet. The
# calling root passes `subnet_id` for its dedicated jumpbox subnet.
#
# Lab mode only: the VM has a public IP. SSH is restricted to one operator
# source CIDR. This is not a production bastion pattern.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.13"
    }
  }
}

resource "azurerm_public_ip" "this" {
  name                = "pip-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard"
  allocation_method   = "Static"
  zones               = var.zone == null ? null : [var.zone]
  tags                = var.tags
}

resource "azurerm_network_security_group" "this" {
  name                = "nsg-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
  # Rules are managed only as standalone azurerm_network_security_rule
  # resources. Never mix inline security_rule blocks with them.
}

resource "azurerm_network_security_rule" "ssh_inbound" {
  name                        = "allow-ssh-from-admin"
  resource_group_name         = var.resource_group_name
  network_security_group_name = azurerm_network_security_group.this.name
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "22"
  source_address_prefix       = var.admin_source_cidr
  destination_address_prefix  = "*"
  description                 = "SSH from the operator's public IP only."
}

resource "azurerm_network_interface" "this" {
  name                = "nic-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.this.id
    primary                       = true
  }
}

resource "azurerm_network_interface_security_group_association" "this" {
  network_interface_id      = azurerm_network_interface.this.id
  network_security_group_id = azurerm_network_security_group.this.id
}

resource "azurerm_linux_virtual_machine" "this" {
  name                  = "vm-${var.name}"
  location              = var.location
  resource_group_name   = var.resource_group_name
  size                  = var.vm_size
  zone                  = var.zone
  network_interface_ids = [azurerm_network_interface.this.id]

  # v6/v7 sizes such as Standard_D2als_v7 only offer an NVMe disk controller.
  # null keeps the platform default (SCSI on older sizes).
  disk_controller_type = var.disk_controller_type

  admin_username                  = var.admin_username
  disable_password_authentication = true

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    name                 = "osdisk-${var.name}"
    caching              = "ReadWrite"
    storage_account_type = var.os_disk_storage_account_type
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = var.image.publisher
    offer     = var.image.offer
    sku       = var.image.sku
    version   = var.image.version
  }

  # Trusted Launch. Needs a Gen2 image and a VM size that supports it.
  secure_boot_enabled = var.trusted_launch_enabled
  vtpm_enabled        = var.trusted_launch_enabled

  tags = var.tags

  # The NSG must be attached before the VM is reachable, and detached only
  # after the VM is gone.
  depends_on = [azurerm_network_interface_security_group_association.this]
}
