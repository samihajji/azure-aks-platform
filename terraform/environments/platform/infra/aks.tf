module "aks" {
  source = "../../../modules/aks-byocni"

  name                = local.suffix
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  subnet_id           = azurerm_subnet.aks_nodes.id

  kubernetes_version = var.kubernetes_version
  node_vm_size       = var.system_node_vm_size
  node_count         = var.system_node_count
  max_pods           = var.system_node_max_pods
  os_disk_size_gb    = var.system_node_os_disk_size_gb

  pod_cidr       = var.pod_cidr
  service_cidr   = var.service_cidr
  dns_service_ip = var.dns_service_ip

  disable_kube_proxy = true

  tags = var.tags
}

# --- Operator access to the Kubernetes API (Entra ID + Azure RBAC) ----------
# Cluster User Role: download the Entra (token-based) kubeconfig.
resource "azurerm_role_assignment" "operator_cluster_user" {
  scope                = module.aks.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = local.operator_object_id
  principal_type       = "User"
  description          = "Operator: az aks get-credentials (user kubeconfig)."
}

# RBAC Cluster Admin: authorizes requests INSIDE Kubernetes. Needed for the
# Day-0 bootstrap (Cilium, Argo CD) and break-glass operations.
resource "azurerm_role_assignment" "operator_rbac_cluster_admin" {
  scope                = module.aks.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = local.operator_object_id
  principal_type       = "User"
  description          = "Operator: cluster-admin through Azure RBAC for Kubernetes."
}

# Bastion native-client tunneling also requires Reader on the AKS cluster and
# on the Bastion resource. A subscription Owner already has it; an operator
# without subscription-wide read would need explicit Reader assignments.
