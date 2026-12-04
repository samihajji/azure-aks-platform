terraform {
  # >= 1.9 for cross-variable validation; `removed` blocks (bootstrap root) need >= 1.7.
  required_version = "~> 1.15"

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
