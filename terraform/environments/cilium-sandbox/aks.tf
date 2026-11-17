resource "azurerm_kubernetes_cluster" "this" {
  name                = "aks-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  node_resource_group = "rg-${local.suffix}-nodes"
  dns_prefix          = "aks-${var.name}"
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Free" # no control-plane SLA; no hourly control-plane charge

  # --- API server: private endpoint only --------------------------------------
  private_cluster_enabled             = true
  private_dns_zone_id                 = "System" # AKS creates and links privatelink.<region>.azmk8s.io
  private_cluster_public_fqdn_enabled = false    # no public DNS record for the private IP
  run_command_enabled                 = false    # no `az aks command invoke`; access is via the SSH tunnel

  # --- Identity and authorization ---------------------------------------------
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks_control_plane.id]
  }

  local_account_disabled            = true # no static admin kubeconfig; Entra tokens only
  role_based_access_control_enabled = true
  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true # Kubernetes authorization via Azure role assignments (identity.tf)
  }

  oidc_issuer_enabled       = false # not needed in this lab (no Workload Identity)
  workload_identity_enabled = false

  # --- Upgrades: off for a 3-5 day disposable lab -------------------------------
  # Quota is 10 vCPU: 2x4 nodes + 2 jumpbox = 10, so there is no headroom for
  # surge nodes. Omitting automatic_upgrade_channel = none.
  node_os_upgrade_channel = "None"

  # Required block in azurerm v5. Manual = classic, explicitly sized node pools
  # (no Node Auto-Provisioning / Karpenter choosing VM sizes for us).
  node_provisioning_profile {
    mode = "Manual"
  }

  # --- System node pool ---------------------------------------------------------
  default_node_pool {
    name                        = "system"
    vm_size                     = var.system_node_vm_size
    node_count                  = var.system_node_count
    vnet_subnet_id              = azurerm_subnet.aks_nodes.id
    os_disk_type                = "Managed" # Dalsv7 has no local disk for ephemeral OS
    os_disk_size_gb             = var.system_node_os_disk_size_gb
    max_pods                    = var.system_node_max_pods
    temporary_name_for_rotation = "tmpsystem"
    # System add-ons and our test pods share these two nodes on purpose.
    only_critical_addons_enabled = false
    tags                         = var.tags

    # Declared explicitly to match what AKS applies by default. Without this
    # block, every plan showed a perpetual in-place diff removing it (config
    # null vs. AKS default "10%"). With 10/10 vCPU quota a surge node cannot
    # be created anyway; upgrades are disabled for this lab (see above).
    upgrade_settings {
      max_surge = "10%"
    }
  }

  # --- Network: BYOCNI ------------------------------------------------------------
  # network_plugin = "none" means AKS installs NO CNI. Nodes stay NotReady until
  # Cilium is installed with Helm. It does NOT disable kube-proxy: AKS still
  # deploys its kube-proxy DaemonSet (the azurerm provider exposes no
  # kube-proxy configuration; that experiment comes later, see README).
  network_profile {
    network_plugin    = "none"
    pod_cidr          = var.pod_cidr
    service_cidr      = var.service_cidr
    dns_service_ip    = var.dns_service_ip
    load_balancer_sku = "standard"
    outbound_type     = "loadBalancer"
  }

  tags = var.tags

  depends_on = [azurerm_role_assignment.aks_cp_subnet_network_contributor]
}
