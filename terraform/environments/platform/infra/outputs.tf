# Operator conveniences. These are never piped into Argo CD or Helm values:
# per-cluster facts that GitOps needs are recorded by hand in the env values
# files (see docs/decisions).

output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "cluster_name" {
  value = module.aks.name
}

output "node_resource_group" {
  value = module.aks.node_resource_group
}

output "aks_private_fqdn" {
  description = "Private API server FQDN (resolves only inside the VNet). Goes into Cilium's k8sServiceHost."
  value       = module.aks.private_fqdn
}

output "oidc_issuer_url" {
  value = module.aks.oidc_issuer_url
}

output "kube_proxy_config_readback" {
  description = "ARM's echo of networkProfile.kubeProxyConfig. Informational: verify with kubectl."
  value       = module.aks.kube_proxy_config_readback
}

output "bastion_id" {
  description = "null when enable_bastion = false."
  value       = one(module.bastion[*].id)
}

output "bastion_tunnel_command" {
  description = "Opens a subshell whose kubeconfig points at the tunnel. null when Bastion is disabled."
  value = var.enable_bastion ? join(" ", [
    "az aks bastion tunnel",
    "-g ${azurerm_resource_group.this.name}",
    "-n ${module.aks.name}",
    "--bastion ${one(module.bastion[*].id)}",
    "--kubeconfig-path ~/.kube/platform.kubeconfig",
    "--port 8443",
  ]) : null
}

output "acr_login_server" {
  value = azurerm_container_registry.this.login_server
}

output "dns_name_servers" {
  description = "Set these as the domain's name servers at the registrar."
  value       = sort(azurerm_dns_zone.this.name_servers)
}

output "aso_controller_client_id" {
  description = "Client ID of ASO's controller identity. Recorded once in argocd/values/aso/values-env.yaml (the documented bootstrap exception)."
  value       = azurerm_user_assigned_identity.aso.client_id
}

output "identities_resource_group_name" {
  description = "Resource group where ASO creates workload identities."
  value       = azurerm_resource_group.identities.name
}
