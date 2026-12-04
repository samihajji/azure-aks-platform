output "id" {
  description = "Bastion resource ID, for `az aks bastion tunnel --bastion`."
  value       = azurerm_bastion_host.this.id
}

output "name" {
  value = azurerm_bastion_host.this.name
}

output "public_ip" {
  value = azurerm_public_ip.this.ip_address
}
