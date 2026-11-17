# ---------------------------------------------------------------------------
# Subscription and placement
# ---------------------------------------------------------------------------

variable "subscription_id" {
  type        = string
  description = "Subscription to deploy into."
  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.subscription_id))
    error_message = "Must be a subscription GUID."
  }
}

variable "location" {
  type        = string
  description = "Workload region. swedencentral: the region where this subscription has the needed VM sizes and quota (see README)."
  default     = "swedencentral"
}

variable "name" {
  type        = string
  description = "Short environment name used in resource names."
  default     = "cilium-sbx"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.name))
    error_message = "3-21 chars, lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource."
  default = {
    project    = "azure-aks-platform"
    component  = "cilium-sandbox"
    lifecycle  = "disposable"
    managed-by = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Address plan (see README for overlap analysis)
# ---------------------------------------------------------------------------

variable "vnet_address_space" {
  type    = list(string)
  default = ["10.40.0.0/16"]
}

variable "aks_nodes_subnet_prefix" {
  type    = string
  default = "10.40.0.0/24"
}

variable "jumpbox_subnet_prefix" {
  type    = string
  default = "10.40.1.0/27"
}

variable "pod_cidr" {
  type        = string
  description = "Pod CIDR given to AKS (BYOCNI requires one). Cilium's own IPAM pool is configured separately in its Helm values; keep them aligned."
  default     = "10.244.0.0/16"
}

variable "service_cidr" {
  type    = string
  default = "10.100.0.0/16"
}

variable "dns_service_ip" {
  type    = string
  default = "10.100.0.10"
  validation {
    condition     = can(cidrhost("${var.dns_service_ip}/32", 0))
    error_message = "Must be an IPv4 address inside service_cidr."
  }
}

# ---------------------------------------------------------------------------
# AKS
# ---------------------------------------------------------------------------

variable "kubernetes_version" {
  type        = string
  description = "Minor version alias (e.g. \"1.36\"). Check `az aks get-versions -l <region>`."
}

variable "system_node_vm_size" {
  type        = string
  description = "System pool VM size. No default: must be available to the subscription in the region, within quota, and meet AKS system-pool minimums."
}

variable "system_node_count" {
  type        = number
  description = "System pool node count. 2 = minimum documented for system pools, and needed for cross-node experiments."
  default     = 2
  validation {
    condition     = var.system_node_count >= 2 && var.system_node_count <= 3
    error_message = "2 or 3 nodes (quota-bound lab)."
  }
}

variable "system_node_os_disk_size_gb" {
  type        = number
  description = "Managed OS disk size per node (GB). Smaller = cheaper disk tier."
  default     = 64
}

variable "system_node_max_pods" {
  type        = number
  description = "Max pods per node (system pools require >= 30)."
  default     = 110
  validation {
    condition     = var.system_node_max_pods >= 30 && var.system_node_max_pods <= 250
    error_message = "Between 30 and 250."
  }
}

# ---------------------------------------------------------------------------
# Jumpbox (module) — toggled with enable_jumpbox
# ---------------------------------------------------------------------------

variable "enable_jumpbox" {
  type        = bool
  description = "true = create the SSH jumpbox (VM, NIC, NSG, public IP). false = remove only those; AKS and VNet stay."
  default     = false
}

variable "jumpbox_vm_size" {
  type        = string
  description = "Jumpbox VM size (must be available to the subscription and within quota)."
  default     = null
  validation {
    condition     = !var.enable_jumpbox || var.jumpbox_vm_size != null
    error_message = "jumpbox_vm_size is required when enable_jumpbox = true."
  }
}

variable "jumpbox_disk_controller_type" {
  type        = string
  description = "null, SCSI or NVMe. NVMe-only sizes (e.g. Standard_D2als_v7) require NVMe."
  default     = null
}

variable "jumpbox_admin_username" {
  type    = string
  default = "labadmin"
}

variable "jumpbox_ssh_public_key" {
  type        = string
  description = "Contents of your jumpbox PUBLIC key (e.g. ~/.ssh/cilium-jumpbox.pub)."
  default     = null
  validation {
    condition     = !var.enable_jumpbox || var.jumpbox_ssh_public_key != null
    error_message = "jumpbox_ssh_public_key is required when enable_jumpbox = true."
  }
}

variable "admin_source_cidr" {
  type        = string
  description = "Your current public IPv4 as /32. The only source allowed to SSH to the jumpbox."
  default     = null
  validation {
    condition     = !var.enable_jumpbox || var.admin_source_cidr != null
    error_message = "admin_source_cidr is required when enable_jumpbox = true."
  }
}
