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
# conditions"). Event Hubs joins the delegation when enabled; Managed Redis
# access policies aren't RBAC and use the custom role at the end of this file.

locals {
  aso_namespace       = "azureserviceoperator-system"
  aso_service_account = "azureserviceoperator-default" # chart default (serviceAccount.create = true)

  # Built-in role definition IDs (az role definition list --name ..., 2026-12-04).
  role_id = {
    reader               = "acdd72a7-3385-48ef-bd42-f606fba81ae7"
    dns_zone_contributor = "befefa01-2a29-4197-83a8-272ff33ce314"
    acr_push             = "8311e382-0749-4cb8-b61a-304f252e45ec"
    eventhubs_sender     = "2b629674-e913-4c01-ae53-ef4638d8f975"
    eventhubs_receiver   = "a638d3c7-ab3a-418d-83e6-5f17a39d4fde"
  }

  # Which roles ASO may assign, per Terraform-owned scope. Data services join
  # only when they're enabled.
  aso_delegation_roles = merge(
    {
      platform_rg = [local.role_id.reader]
      dns_zone    = [local.role_id.dns_zone_contributor]
      acr         = [local.role_id.acr_push]
    },
    var.enable_eventhubs ? { eventhubs = [local.role_id.eventhubs_sender, local.role_id.eventhubs_receiver] } : {},
  )

  # Allow writing/deleting role assignments only for the listed roles and only
  # for service principals (managed identities are service principals).
  aso_delegation_condition = {
    for scope, roles in local.aso_delegation_roles :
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

  aso_delegation_scope = merge(
    {
      platform_rg = azurerm_resource_group.this.id
      dns_zone    = azurerm_dns_zone.this.id
      acr         = azurerm_container_registry.this.id
    },
    var.enable_eventhubs ? { eventhubs = azurerm_eventhub_namespace.this[0].id } : {},
  )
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

# GETs on Terraform-owned resources: the read-only ManagedCluster mirror
# (reconcile-policy: skip, OIDC issuer export) and the owners that ASO
# resources reference by ARM ID (DNS zone, registry).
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

# Managed Redis access policies aren't Azure RBAC role assignments, so the
# delegation above can't cover them. A custom role with exactly the
# access-policy-assignment operations (az provider operation show
# --namespace Microsoft.Cache), assigned on the cache only. The built-in
# "Azure Managed Redis Contributor" would also allow managing the cache itself.
resource "azurerm_role_definition" "redis_access_policy_writer" {
  count = var.enable_redis ? 1 : 0

  name        = "Managed Redis Access Policy Assignment Writer (${local.suffix})"
  scope       = azurerm_resource_group.this.id
  description = "Read the cache and manage its data access policy assignments; nothing else."

  permissions {
    actions = [
      "Microsoft.Cache/redisEnterprise/read",
      "Microsoft.Cache/redisEnterprise/databases/read",
      "Microsoft.Cache/redisEnterprise/databases/accessPolicyAssignments/read",
      "Microsoft.Cache/redisEnterprise/databases/accessPolicyAssignments/write",
      "Microsoft.Cache/redisEnterprise/databases/accessPolicyAssignments/delete",
    ]
  }

  assignable_scopes = [azurerm_resource_group.this.id]
}

resource "azurerm_role_assignment" "aso_redis_access_policies" {
  count = var.enable_redis ? 1 : 0

  scope              = azurerm_managed_redis.this[0].id
  role_definition_id = azurerm_role_definition.redis_access_policy_writer[0].role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.aso.principal_id
  principal_type     = "ServicePrincipal"
  description        = "ASO: grant workload identities the Redis default access policy."
}
