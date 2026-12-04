# Same backend as the infra root; a different key. After the handover this
# state is empty (only `removed` blocks remain in the configuration).
terraform {
  backend "azurerm" {
    use_azuread_auth     = true
    storage_account_name = "sttfstateneu001lab"
    container_name       = "tfstate"
    key                  = "environments/platform-bootstrap.tfstate"
  }
}
