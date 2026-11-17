output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "cluster_name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "node_resource_group" {
  value = azurerm_kubernetes_cluster.this.node_resource_group
}

output "aks_private_fqdn" {
  description = "Private API server FQDN (resolves only inside the VNet). Used as the SSH forward target and as tls-server-name."
  value       = azurerm_kubernetes_cluster.this.private_fqdn
}

output "jumpbox_public_ip" {
  description = "null when enable_jumpbox = false."
  value       = one(module.jumpbox[*].public_ip)
}

output "jumpbox_private_ip" {
  value = one(module.jumpbox[*].private_ip)
}

output "ssh_tunnel_command" {
  description = "Local-forward to the private API. null when the jumpbox is disabled."
  value = var.enable_jumpbox ? join(" ", [
    "ssh -N -T",
    "-L 127.0.0.1:8443:${azurerm_kubernetes_cluster.this.private_fqdn}:443",
    "-i ~/.ssh/cilium-jumpbox -o IdentitiesOnly=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=30",
    "${var.jumpbox_admin_username}@${one(module.jumpbox[*].public_ip)}",
  ]) : null
}
