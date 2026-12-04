# Same storage account and container as the bootstrap root and the Phase 1
# sandbox; a different key. The backend is in North Europe while this root
# deploys to Sweden Central: state location and workload location are
# independent. Never recreate or move the backend.
terraform {
  backend "azurerm" {
    use_azuread_auth     = true
    storage_account_name = "sttfstateneu001lab"
    container_name       = "tfstate"
    key                  = "environments/platform-infra.tfstate"
  }
}
