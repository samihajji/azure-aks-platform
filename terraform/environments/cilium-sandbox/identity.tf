# --- AKS control-plane identity ---------------------------------------------
# User-assigned, so its principal exists BEFORE the cluster and the subnet role
# assignment below can be in place when AKS first touches the subnet.
resource "azurerm_user_assigned_identity" "aks_control_plane" {
  name                = "id-aks-cp-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Documented minimum for a bring-your-own subnet: Network Contributor on the
# node subnet (not the whole VNet, not the resource group).
resource "azurerm_role_assignment" "aks_cp_subnet_network_contributor" {
  scope                = azurerm_subnet.aks_nodes.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.aks_control_plane.principal_id
  principal_type       = "ServicePrincipal"
  description          = "AKS control plane: join/read the BYO node subnet."
}

# --- Operator access to the Kubernetes API (Entra ID + Azure RBAC) ----------
# Cluster User Role: lets you download the (Entra, token-based) kubeconfig.
resource "azurerm_role_assignment" "operator_cluster_user" {
  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = data.azurerm_client_config.current.object_id
  principal_type       = "User"
  description          = "Operator: az aks get-credentials (user kubeconfig)."
}

# RBAC Cluster Admin: authorizes requests INSIDE Kubernetes (Azure RBAC for
# Kubernetes authorization). Needed to install Cilium cluster-wide.
resource "azurerm_role_assignment" "operator_rbac_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
  principal_type       = "User"
  description          = "Operator: cluster-admin through Azure RBAC for Kubernetes."
}
