# Private AKS cluster with Bring Your Own CNI (no network plugin) and the
# AKS-managed kube-proxy disabled, ready for upstream Cilium with kube-proxy
# replacement.
#
# Owns: the control-plane user-assigned identity, its Network Contributor
# grant on the node subnet, the managed cluster, and the AzAPI patch that
# disables kube-proxy.
# Does NOT own: provider configuration, resource group, VNet or subnet, the
# operator's role assignments, the CNI itself (installed by the bootstrap
# root), or anything inside the cluster.
#
# After apply the nodes are NotReady until a CNI is installed. AKS node
# auto-repair reboots, reimages and redeploys NotReady nodes after ~5 minutes,
# so we install Cilium promptly (see the platform README).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.14"
    }
  }
}

# --- Control-plane identity ----------------------------------------------------
# User-assigned, so its principal exists BEFORE the cluster and the subnet role
# assignment below is in place when AKS first touches the subnet.
resource "azurerm_user_assigned_identity" "control_plane" {
  name                = "id-aks-cp-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# Documented minimum for a bring-your-own subnet: Network Contributor on the
# node subnet only (not the VNet, not the resource group).
resource "azurerm_role_assignment" "control_plane_subnet" {
  scope                = var.subnet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
  description          = "AKS control plane: join/read the BYO node subnet."
}

# --- Managed cluster -------------------------------------------------------------
resource "azurerm_kubernetes_cluster" "this" {
  name                = "aks-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  node_resource_group = "rg-${var.name}-nodes"
  dns_prefix          = "aks-${var.name}"
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Free" # no control-plane SLA; no hourly control-plane charge

  # API server: private endpoint only. No public FQDN, no run-command; the only
  # way in is Azure Bastion native-client tunneling (see the bastion module).
  private_cluster_enabled             = true
  private_dns_zone_id                 = "System" # AKS creates and links privatelink.<region>.azmk8s.io
  private_cluster_public_fqdn_enabled = false
  run_command_enabled                 = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.control_plane.id]
  }

  # Entra ID authentication + Azure RBAC authorization; no static admin kubeconfig.
  local_account_disabled            = true
  role_based_access_control_enabled = true
  azure_active_directory_role_based_access_control {
    tenant_id          = var.tenant_id
    azure_rbac_enabled = true
  }

  # Microsoft Entra Workload ID: the OIDC issuer publishes the keys that Entra
  # uses to validate projected ServiceAccount tokens; the AKS-managed mutating
  # webhook injects the token volume and AZURE_* environment variables.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # Upgrades are manual. A surge node (+4 vCPU) doesn't fit the 10-vCPU
  # regional quota, and maxUnavailable can't be set on system pools.
  node_os_upgrade_channel = "None"

  # Required block in azurerm v5. Manual = explicitly sized node pools
  # (no node auto-provisioning choosing VM sizes).
  node_provisioning_profile {
    mode = "Manual"
  }

  # Only the Azure Disk CSI driver. Nothing in the planned workload needs a
  # PVC, and the other drivers add DaemonSets that cost memory.
  storage_profile {
    disk_driver_enabled         = true
    file_driver_enabled         = false
    blob_driver_enabled         = false
    snapshot_controller_enabled = false
  }

  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_vm_size
    node_count                  = var.node_count
    vnet_subnet_id              = var.subnet_id
    os_disk_type                = "Managed" # Dasv7 has no local disk for an ephemeral OS disk
    os_disk_size_gb             = var.os_disk_size_gb
    max_pods                    = var.max_pods
    temporary_name_for_rotation = "tmpsystem"
    # Platform add-ons and the workload share the two system nodes on purpose
    # (quota allows no user pool).
    only_critical_addons_enabled = false
    tags                         = var.tags

    # Declared to match what AKS applies by default; without it every plan
    # shows a perpetual diff (seen in Phase 1). Surge can't run within quota.
    upgrade_settings {
      max_surge = "10%"
    }
  }

  # BYOCNI: AKS installs no CNI. pod_cidr must equal Cilium's cluster-pool
  # range (the control plane routes to pods through it).
  network_profile {
    network_plugin    = "none"
    pod_cidr          = var.pod_cidr
    service_cidr      = var.service_cidr
    dns_service_ip    = var.dns_service_ip
    load_balancer_sku = "standard"
    outbound_type     = "loadBalancer"
  }

  tags = var.tags

  depends_on = [azurerm_role_assignment.control_plane_subnet]
}

# --- Disable the AKS-managed kube-proxy -----------------------------------------
# azurerm 5.15 exposes no kube-proxy setting, so this patches the cluster
# through AzAPI.
#
# The API version MUST be a -preview one: kubeProxyConfig exists only in the
# preview managedClusters schemas. Checked 2026-11-30 in azure-rest-api-specs:
# present in 2026-09-02-preview, absent from stable 2026-09-01. In Phase 1 a
# stable version accepted the PUT, reported success and silently dropped the
# property. Requires the KubeProxyConfigurationPreview feature (Registered).
#
# Applied in the same run as the cluster, so kube-proxy is removed before any
# CNI exists. Verify on the cluster: `kubectl -n kube-system get ds kube-proxy`
# must return NotFound. Re-check after any later change to the cluster made
# through azurerm (stable API), which doesn't know this property.
#
# Lifecycle: removing this resource does NOT restore kube-proxy. To roll back,
# apply with enabled = true first, then remove the resource.
resource "azapi_update_resource" "disable_kube_proxy" {
  count = var.disable_kube_proxy ? 1 : 0

  type        = "Microsoft.ContainerService/managedClusters@${var.kube_proxy_api_version}"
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

  # Echo the property back so plan/state show what ARM stored. In Phase 1 the
  # readback after a successful disable was `{}`: trust the cluster, not this.
  response_export_values = ["properties.networkProfile.kubeProxyConfig"]
}
