output "id" {
  value = azurerm_kubernetes_cluster.this.id
}

output "name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "node_resource_group" {
  value = azurerm_kubernetes_cluster.this.node_resource_group
}

output "private_fqdn" {
  description = "Private API server FQDN (resolves only inside the VNet). Cilium's k8sServiceHost and the kubeconfig tls-server-name."
  value       = azurerm_kubernetes_cluster.this.private_fqdn
}

output "oidc_issuer_url" {
  description = "OIDC issuer for Workload ID federated credentials."
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "kubelet_object_id" {
  description = "Principal (object) ID of the AKS-created kubelet identity, for image-pull role assignments."
  value       = azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
}

output "control_plane_principal_id" {
  value = azurerm_user_assigned_identity.control_plane.principal_id
}

output "kube_proxy_config_readback" {
  description = "What ARM returned for networkProfile.kubeProxyConfig. Informational only: verify on the cluster."
  value       = try(azapi_update_resource.disable_kube_proxy[0].output.properties.networkProfile.kubeProxyConfig, null)
}
