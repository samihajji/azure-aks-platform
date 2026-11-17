variable "subscription_id" {
  type        = string
  description = "Subscription that holds the Terraform state storage."
  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.subscription_id))
    error_message = "Must be a subscription GUID."
  }
}

variable "location" {
  type    = string
  default = "northeurope"
}

variable "resource_group_name" {
  type    = string
  default = "rg-tfstate-neu"
}

variable "storage_account_name" {
  type        = string
  description = "Globally unique, 3-24 lowercase letters and digits."
  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "3-24 lowercase letters and digits only."
  }
}

variable "container_name" {
  type    = string
  default = "tfstate"
}

variable "tags" {
  type = map(string)
  default = {
    project    = "azure-aks-platform"
    component  = "tfstate"
    managed-by = "terraform"
  }
}
