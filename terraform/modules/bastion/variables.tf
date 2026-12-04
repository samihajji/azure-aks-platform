variable "name" {
  type        = string
  description = "Bastion host name; the NSG and public IP are named nsg-<name> and pip-<name>."
}

variable "location" {
  type        = string
  description = "Azure region (same as the VNet)."
}

variable "resource_group_name" {
  type        = string
  description = "Existing resource group owned by the calling root."
}

variable "subnet_id" {
  type        = string
  description = "ID of the calling root's subnet named exactly AzureBastionSubnet, /26 or larger, dedicated to Bastion."
  validation {
    condition     = endswith(var.subnet_id, "/subnets/AzureBastionSubnet")
    error_message = "The subnet must be named exactly AzureBastionSubnet."
  }
}

variable "scale_units" {
  type        = number
  description = "Bastion instances. 2 is the Standard minimum and is included in the base hourly price."
  default     = 2
  validation {
    condition     = var.scale_units >= 2 && var.scale_units <= 50
    error_message = "Between 2 and 50."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource in the module."
  default     = {}
}
