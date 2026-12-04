provider "azurerm" {
  features {}

  subscription_id = var.subscription_id

  # Don't let Terraform register resource providers as a side effect of plan or
  # apply. Registration is a subscription-wide change: the operator runs it
  # explicitly (`az provider register -n <namespace>`, see README).
  resource_provider_registrations = "none"
}

provider "azapi" {
  subscription_id = var.subscription_id
}
