data "azurerm_client_config" "current" {} # who am I? object_id = your Entra user

resource "azurerm_resource_group" "tfstate" {
  name     = var.resource_group_name
  location = var.location
  tags     = var.tags
}

resource "azurerm_storage_account" "tfstate" { # ≈ the S3 bucket's account-level settings
  name                     = var.storage_account_name
  resource_group_name      = azurerm_resource_group.tfstate.name
  location                 = azurerm_resource_group.tfstate.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS" # cheapest; 3 copies in one datacentre

  https_traffic_only_enabled = true # ≈ deny aws:SecureTransport = false
  min_tls_version            = "TLS1_2"

  allow_nested_items_to_be_public = false # ≈ S3 Block Public Access: no anonymous containers/blobs
  shared_access_key_enabled       = false # no account keys or key-signed SAS: Entra identities only
  default_to_oauth_authentication = true  # portal uses your identity, not keys
  local_user_enabled              = false # no SFTP/local users

  blob_properties {
    versioning_enabled = true # ≈ S3 versioning: every state write keeps the previous version
    delete_retention_policy { # soft delete for blobs
      days = 30
    }
    container_delete_retention_policy { # soft delete for the container
      days = 30
    }
  }

  tags = var.tags

  lifecycle {
    prevent_destroy = true # Terraform refuses to plan its deletion
  }
}

resource "azurerm_storage_container" "tfstate" {
  name                  = var.container_name
  storage_account_id    = azurerm_storage_account.tfstate.id # v5: created through ARM, not the data plane
  container_access_type = "private"
}

resource "azurerm_role_assignment" "operator_state_access" {  # ≈ an IAM policy granting you the objects
  scope                = azurerm_storage_container.tfstate.id # least privilege: this container only
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
  principal_type       = "User"
  description          = "Terraform state read/write/lease for the operator."
}

resource "azurerm_management_lock" "tfstate" { # no direct AWS equivalent: guards against portal/CLI deletes too
  name       = "tfstate-cannot-delete"
  scope      = azurerm_storage_account.tfstate.id
  lock_level = "CanNotDelete"
  notes      = "Holds Terraform remote state for all environments."
}
