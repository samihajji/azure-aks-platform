output "vm_id" {
  description = "Resource ID of the jumpbox VM."
  value       = azurerm_linux_virtual_machine.this.id
}

output "private_ip" {
  description = "Private IP of the jumpbox NIC."
  value       = azurerm_network_interface.this.private_ip_address
}

output "public_ip" {
  description = "Static public IP used for SSH."
  value       = azurerm_public_ip.this.ip_address
}

output "admin_username" {
  description = "Linux admin username."
  value       = var.admin_username
}

output "ssh_command" {
  description = "Base SSH command. Add -i <private key> and any -L forwards yourself."
  value       = "ssh ${var.admin_username}@${azurerm_public_ip.this.ip_address}"
}
