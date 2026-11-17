terraform {
  backend "azurerm" {
    use_azuread_auth     = true # Entra ID to the data plane; tenant comes from az CLI
    storage_account_name = "sttfstateneu001lab"
    container_name       = "tfstate"
    key                  = "bootstrap/state-storage.tfstate"
  }
}
