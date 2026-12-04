variable "name" {
  type        = string
  description = "Base name; resources are named aks-<name>, id-aks-cp-<name>, rg-<name>-nodes."
}

variable "location" {
  type        = string
  description = "Azure region."
}

variable "resource_group_name" {
  type        = string
  description = "Existing resource group owned by the calling root."
}

variable "tenant_id" {
  type        = string
  description = "Entra tenant for Entra ID + Azure RBAC authentication."
}

variable "subnet_id" {
  type        = string
  description = "ID of the calling root's node subnet (BYO subnet)."
}

variable "kubernetes_version" {
  type        = string
  description = "Exact version, e.g. \"1.36.5\". Check `az aks get-versions -l <region>` and the Cilium release's tested Kubernetes versions."
}

variable "node_vm_size" {
  type        = string
  description = "System pool VM size. No default: must be offered to the subscription in the region, within family and regional quota, and meet the AKS system-pool minimums."
}

variable "node_count" {
  type        = number
  description = "System pool node count."
  default     = 2
  validation {
    condition     = var.node_count >= 2 && var.node_count <= 3
    error_message = "2 or 3 nodes (quota-bound lab)."
  }
}

variable "os_disk_size_gb" {
  type        = number
  description = "Managed OS disk size per node (GB)."
  default     = 64
}

variable "max_pods" {
  type        = number
  description = "Max pods per node. Also drives kube-reserved memory: min(20 MB x max_pods + 50 MB, 25% of node memory)."
  default     = 60
  validation {
    condition     = var.max_pods >= 30 && var.max_pods <= 250
    error_message = "Between 30 and 250 (system pools require >= 30)."
  }
}

variable "pod_cidr" {
  type        = string
  description = "Pod CIDR given to AKS. Must equal Cilium's cluster-pool range."
}

variable "service_cidr" {
  type = string
}

variable "dns_service_ip" {
  type        = string
  description = "CoreDNS Service IP, inside service_cidr."
}

variable "disable_kube_proxy" {
  type        = bool
  description = "Disable the AKS-managed kube-proxy DaemonSet (preview). true for Cilium kube-proxy replacement."
  default     = true
}

variable "kube_proxy_api_version" {
  type        = string
  description = "managedClusters API version for the kube-proxy patch. Must be a -preview version whose schema contains networkProfile.kubeProxyConfig."
  default     = "2026-09-02-preview"
  validation {
    condition     = endswith(var.kube_proxy_api_version, "-preview")
    error_message = "Must be a -preview API version; stable versions silently drop kubeProxyConfig."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource in the module."
  default     = {}
}
