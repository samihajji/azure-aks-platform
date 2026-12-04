# Registry for the images this project builds (only the modified Astronomy
# Shop services; unmodified services keep using upstream images).
#
# Basic: the cheapest SKU. It has no private endpoints, so the registry is
# reached over its public endpoint with Entra authentication only.
resource "azurerm_container_registry" "this" {
  name                = var.acr_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Basic"

  admin_enabled                 = false # no shared username/password
  anonymous_pull_enabled        = false
  public_network_access_enabled = true # Basic has no private endpoints

  tags = var.tags
}

# Image pull by the nodes: the AKS-created kubelet identity, not any
# application identity (those are Workload ID identities managed by ASO).
resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                = azurerm_container_registry.this.id
  role_definition_name = "AcrPull"
  principal_id         = module.aks.kubelet_object_id
  principal_type       = "ServicePrincipal"
  description          = "AKS kubelet: pull images from the platform registry."
}
