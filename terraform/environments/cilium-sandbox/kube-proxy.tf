# Disable the AKS-managed kube-proxy DaemonSet so that Cilium's kube-proxy replacement owns Service handling.
#
# azurerm doesn't expose networkProfile.kubeProxyConfig, so this patches the managed cluster through AzAPI.
#
# The API version MUST be a *preview* version:
#   - kubeProxyConfig exists only in the preview managedClusters schemas
#     (Microsoft Learn: "AKS API version must be 2022-08-02-preview or later"; the managedClusters
#     change log adds the property in each -preview version, not in the stable ones).
#   - On the first attempt, the stable 2026-08-01 accepted the PUT and silently dropped the unknown
#     property: apply succeeded, the ARM response had no kubeProxyConfig, and the
#     kube-proxy DaemonSet stayed (see the sandbox README, "Kube-proxy replacement").
#   - Requires feature KubeProxyConfigurationPreview = Registered on the subscription.
#
# Lifecycle: removing this resource does NOT restore kube-proxy. To roll back, first apply with
# enabled = true, then remove the resource.
resource "azapi_update_resource" "disable_kube_proxy" {
  type        = "Microsoft.ContainerService/managedClusters@2026-07-02-preview"
  resource_id = azurerm_kubernetes_cluster.this.id

  body = {
    properties = {
      networkProfile = {
        kubeProxyConfig = {
          enabled = false
        }
      }
    }
  }

  # Echo the property back so the plan/state shows what ARM actually stored.
  response_export_values = ["properties.networkProfile.kubeProxyConfig"]
}
