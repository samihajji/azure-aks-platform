# Azure Service Operator (ASO): the one Terraform-owned bootstrap identity.
#
# ASO manages the platform's workload identities from Git (user-assigned
# identities, federated credentials, role assignments). It can't create the
# identity it authenticates with, so that identity, its federated credential
# and its permissions are created here. Everything ASO then creates lives in
# the dedicated identities resource group.
#
# Least privilege: ASO gets no Owner/Contributor anywhere. Its right to create
# role assignments is split per scope and constrained by ABAC conditions to the
# specific roles each scope needs, granted to service principals only
# (Microsoft Learn: "Examples to delegate Azure role assignment management with
# conditions"). Extend the role lists when new scopes are added (Event Hubs,
# Managed Redis).

locals {
  aso_namespace       = "azureserviceoperator-system"
  aso_service_account = "azureserviceoperator-default" # chart default (serviceAccount.create = true)

  # Built-in role definition IDs (az role definition list --name ..., 2026-12-04).
  role_id = {
    reader               = "acdd72a7-3385-48ef-bd42-f606fba81ae7"
    dns_zone_contributor = "befefa01-2a29-4197-83a8-272ff33ce314"
    acr_push             = "8311e382-0749-4cb8-b61a-304f252e45ec"
  }

  # Allow writing/deleting role assignments only for the listed roles and only
  # for service principals (managed identities are service principals).
  aso_delegation_condition = {
    for scope, roles in {
      platform_rg = [local.role_id.reader]
      dns_zone    = [local.role_id.dns_zone_contributor]
      acr         = [local.role_id.acr_push]
    } :
    scope => <<-EOT
      (
       (
        !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
       )
       OR
       (
        @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", roles)}}
        AND
        @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
       )
      )
      AND
      (
       (
        !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
       )
       OR
       (
        @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", roles)}}
        AND
        @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
       )
      )
    EOT
  }

  aso_delegation_scope = {
    platform_rg = azurerm_resource_group.this.id
    dns_zone    = azurerm_dns_zone.this.id
    acr         = azurerm_container_registry.this.id
  }
}

# Where ASO creates the workload identities. Terraform owns the group; ASO
# owns what's inside it.
resource "azurerm_resource_group" "identities" {
  name     = "rg-${local.suffix}-identities"
  location = var.location
  tags     = var.tags
}

resource "azurerm_user_assigned_identity" "aso" {
  name                = "id-aso-controller-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Workload ID trust: tokens issued by this cluster's OIDC issuer for the ASO
# controller's ServiceAccount can be exchanged for this identity's Entra token.
resource "azurerm_federated_identity_credential" "aso" {
  name                      = "aso-controller"
  user_assigned_identity_id = azurerm_user_assigned_identity.aso.id
  issuer                    = module.aks.oidc_issuer_url
  subject                   = "system:serviceaccount:${local.aso_namespace}:${local.aso_service_account}"
  audience                  = ["api://AzureADTokenExchange"]
}

# Create/update/delete user-assigned identities and their federated
# credentials, only inside the identities resource group.
resource "azurerm_role_assignment" "aso_identities" {
  scope                = azurerm_resource_group.identities.id
  role_definition_name = "Managed Identity Contributor"
  principal_id         = azurerm_user_assigned_identity.aso.principal_id
  principal_type       = "ServicePrincipal"
  description          = "ASO: manage workload identities and federated credentials."
}

# Read-only mirrors (reconcile-policy: skip) of Terraform-owned resources:
# the ManagedCluster (OIDC issuer export), the DNS zone and the registry.
resource "azurerm_role_assignment" "aso_reader" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Reader"
  principal_id         = azurerm_user_assigned_identity.aso.principal_id
  principal_type       = "ServicePrincipal"
  description          = "ASO: GET Terraform-owned resources it mirrors read-only."
}

# Constrained delegation: role assignments for workload identities, per scope.
resource "azurerm_role_assignment" "aso_delegation" {
  for_each = local.aso_delegation_scope

  scope                = each.value
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azurerm_user_assigned_identity.aso.principal_id
  principal_type       = "ServicePrincipal"
  condition            = local.aso_delegation_condition[each.key]
  condition_version    = "2.0"
  description          = "ASO: assign only the allowed role(s) on this scope to service principals."
}
