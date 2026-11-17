variable "name" {
  type        = string
  description = "Base name; resources are named pip-<name>, nsg-<name>, nic-<name>, vm-<name>."
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,40}[a-z0-9]$", var.name))
    error_message = "3-42 chars: lowercase letters, digits and hyphens; must not start or end with a hyphen."
  }
}

variable "location" {
  type        = string
  description = "Azure region, e.g. the calling root's location."
}

variable "resource_group_name" {
  type        = string
  description = "Existing resource group owned by the calling root."
}

variable "subnet_id" {
  type        = string
  description = "ID of the calling root's dedicated jumpbox subnet."
}

variable "admin_username" {
  type        = string
  description = "Linux admin username (SSH key auth only)."
  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,31}$", var.admin_username)) && !contains(["root", "admin", "administrator"], var.admin_username)
    error_message = "Lowercase Linux username; reserved names such as root/admin are not allowed."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "OpenSSH public key contents (ssh-ed25519 or ssh-rsa >= 2048 bit). Never a private key."
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) [A-Za-z0-9+/=]+", var.ssh_public_key))
    error_message = "Must be an OpenSSH public key starting with ssh-ed25519 or ssh-rsa."
  }
}

variable "admin_source_cidr" {
  type        = string
  description = "Only source allowed to reach TCP/22. Normally the operator's current public IP as /32."
  validation {
    condition = (
      can(cidrhost(var.admin_source_cidr, 0)) &&
      can(regex("^\\d+\\.\\d+\\.\\d+\\.\\d+/\\d+$", var.admin_source_cidr)) &&
      tonumber(split("/", var.admin_source_cidr)[1]) >= 24
    )
    error_message = "Must be an IPv4 CIDR with prefix /24 or longer (normally /32). 0.0.0.0/0 and other broad ranges are rejected."
  }
}

variable "vm_size" {
  type        = string
  description = "VM size. No default: pick one that is available to the subscription in this region and fits quota."
}

variable "disk_controller_type" {
  type        = string
  description = "Disk controller: null (platform default), \"SCSI\" or \"NVMe\". NVMe-only sizes (e.g. *_v7) need \"NVMe\" and an NVMe-capable image."
  default     = null
  validation {
    condition     = var.disk_controller_type == null || contains(["SCSI", "NVMe"], coalesce(var.disk_controller_type, "SCSI"))
    error_message = "null, SCSI or NVMe."
  }
}

variable "zone" {
  type        = string
  description = "Optional availability zone (\"1\", \"2\", \"3\"). null = no zone. Public IP and VM follow it."
  default     = null
}

variable "os_disk_storage_account_type" {
  type        = string
  description = "OS disk type. Standard_LRS is the cheapest."
  default     = "Standard_LRS"
  validation {
    condition     = contains(["Standard_LRS", "StandardSSD_LRS", "Premium_LRS"], var.os_disk_storage_account_type)
    error_message = "Standard_LRS, StandardSSD_LRS or Premium_LRS."
  }
}

variable "os_disk_size_gb" {
  type        = number
  description = "OS disk size in GB. null = image default."
  default     = 30
}

variable "image" {
  type = object({
    publisher = string
    offer     = string
    sku       = string
    version   = string
  })
  description = "Marketplace image. Default: Ubuntu Server 24.04 LTS (Gen2)."
  default = {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }
}

variable "trusted_launch_enabled" {
  type        = bool
  description = "Enable Secure Boot + vTPM (Trusted Launch). Requires a Gen2 image and a supporting VM size."
  default     = true
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource in the module."
  default     = {}
}
