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
  description = "Workload region. swedencentral: where this subscription has the needed VM sizes and quota (see docs/architecture)."
  default     = "swedencentral"
}

variable "name" {
  type        = string
  description = "Short environment name used in resource names."
  default     = "platform"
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
    component  = "platform"
    lifecycle  = "long-lived-lab"
    managed-by = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Address plan (see README for the overlap check)
# ---------------------------------------------------------------------------

variable "vnet_address_space" {
  type    = list(string)
  default = ["10.50.0.0/16"]
}

variable "aks_nodes_subnet_prefix" {
  type    = string
  default = "10.50.0.0/24"
}

variable "bastion_subnet_prefix" {
  type        = string
  description = "AzureBastionSubnet. Must be /26 or larger."
  default     = "10.50.1.0/26"
  validation {
    condition     = tonumber(split("/", var.bastion_subnet_prefix)[1]) <= 26
    error_message = "Azure Bastion requires a /26 or larger subnet."
  }
}

variable "pod_cidr" {
  type        = string
  description = "Pod CIDR given to AKS (BYOCNI requires one). Must equal Cilium's cluster-pool range in argocd/values/cilium/values.yaml."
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
  description = "Exact version, e.g. \"1.36.5\". Must be offered by AKS in the region and tested by the pinned Cilium release."
}

variable "system_node_vm_size" {
  type        = string
  description = "System pool VM size. No default: check offer (az vm list-skus) and family + regional quota (az vm list-usage) first."
}

variable "system_node_count" {
  type    = number
  default = 2
}

variable "system_node_max_pods" {
  type    = number
  default = 60
}

variable "system_node_os_disk_size_gb" {
  type    = number
  default = 64
}

variable "operator_object_id" {
  type        = string
  description = "Entra object ID of the human operator who gets cluster access. null = the identity running Terraform."
  default     = null
}

# ---------------------------------------------------------------------------
# Azure Bastion: toggled with enable_bastion (billed hourly while it exists)
# ---------------------------------------------------------------------------

variable "enable_bastion" {
  type        = bool
  description = "true = create Bastion (NSG, public IP, host). false = remove only those; the subnet, AKS and VNet stay. Without Bastion the private API is unreachable."
  default     = false
}

variable "bastion_scale_units" {
  type    = number
  default = 2
}

# ---------------------------------------------------------------------------
# Container registry and DNS
# ---------------------------------------------------------------------------

variable "acr_name" {
  type        = string
  description = "Globally unique registry name, 5-50 alphanumeric characters. Check with `az acr check-name -n <name>`."
  validation {
    condition     = can(regex("^[a-zA-Z0-9]{5,50}$", var.acr_name))
    error_message = "5-50 alphanumeric characters."
  }
}

variable "dns_zone_name" {
  type        = string
  description = "Public DNS zone for the platform's registered domain, e.g. example.com. The registrar's NS records must point at the zone's name servers."
}

# ---------------------------------------------------------------------------
# Managed data services for the Astronomy Shop (each off until rolled out)
# ---------------------------------------------------------------------------

variable "enable_redis" {
  type        = bool
  description = "Azure Managed Redis (cart). Private endpoint only, Entra-only auth."
  default     = false
}

variable "enable_postgres" {
  type        = bool
  description = "PostgreSQL Flexible Server (product-catalog, accounting). VNet-integrated, Entra-only auth."
  default     = false
}

variable "enable_eventhubs" {
  type        = bool
  description = "Event Hubs Standard with the Kafka endpoint (checkout produces, accounting consumes). Private endpoint only, Entra-only auth."
  default     = false
}

variable "postgres_subnet_prefix" {
  type        = string
  description = "Delegated subnet for PostgreSQL Flexible Server (/28 minimum)."
  default     = "10.50.2.0/28"
}

variable "private_endpoints_subnet_prefix" {
  type    = string
  default = "10.50.3.0/27"
}

variable "redis_sku_name" {
  type        = string
  description = "Azure Managed Redis SKU. Balanced_B0 is the smallest (lab)."
  default     = "Balanced_B0"
}

variable "postgres_version" {
  type        = string
  description = "PostgreSQL major version (az postgres flexible-server list-skus -l <region>: 11-18 offered on 2026-12-04)."
  default     = "17"
}

variable "postgres_sku_name" {
  type = string
  # Intended: B_Standard_B1ms (~$0.02/h). On 2026-12-04 Sweden Central refused
  # every burstable size (B1ms with no zone and in zones 1-3, B2s) with
  # RegionalAllocationFailed, so the server starts on the smallest General
  # Purpose size (2 vCores, ~$0.19/h; owner decision). Compute scales down to
  # B1ms in place (with a restart) once capacity returns.
  default = "GP_Standard_D2ds_v5"
}

variable "postgres_zone" {
  type        = string
  description = "Availability zone for the PostgreSQL server (1-3), or null to let Azure pick. Pin one when Azure reports RegionalAllocationFailed for the SKU without a zone."
  default     = null
}

variable "postgres_entra_admin_upn" {
  type        = string
  description = "UPN of the human Entra administrator of the PostgreSQL server (creates the workload roles). Required when enable_postgres = true. Keep it in terraform.tfvars (git-ignored)."
  default     = null
  validation {
    condition     = !var.enable_postgres || var.postgres_entra_admin_upn != null
    error_message = "postgres_entra_admin_upn is required when enable_postgres = true."
  }
}
