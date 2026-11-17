provider "azurerm" {
  features {} # required in azurerm, even when empty

  subscription_id     = var.subscription_id # explicit, so you can't apply to the wrong subscription
  storage_use_azuread = true                # use Entra ID, not account keys, for blob data-plane calls
}
