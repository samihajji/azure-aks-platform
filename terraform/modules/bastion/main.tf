# Azure Bastion (Standard) with native-client tunneling, for reaching private
# endpoints such as the AKS API server from an operator workstation:
#   az aks bastion tunnel ...            (AKS API, port 443)
#   az network bastion tunnel --target-ip-address ...  (IP-based connection)
#
# Owns: the NSG on AzureBastionSubnet and its rules, the subnet association,
# a Standard static public IP, and the Bastion host.
# Does NOT own: provider configuration, resource group, VNet, or the
# AzureBastionSubnet itself (the calling root owns the address plan, and the
# subnet costs nothing when Bastion is removed).
#
# Cost: Bastion bills per hour while it exists and can't be stopped. The
# calling root wraps this module in a count so it can be removed overnight.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15"
    }
  }
}

locals {
  # The documented rule set for AzureBastionSubnet (Microsoft Learn:
  # "Configure NSG rules for Azure Bastion"). Azure validates these when an NSG
  # is attached to the Bastion subnet; omitting one breaks Bastion.
  rules = {
    # --- Inbound ---------------------------------------------------------------
    # Clients reach Bastion's public IP on 443. Access control is Entra ID sign-in
    # plus Azure RBAC (Reader on Bastion and on the target), not a source-IP list,
    # so a changing home IP needs no change here.
    "allow-https-inbound" = {
      priority    = 100
      direction   = "Inbound"
      protocol    = "Tcp"
      source      = "Internet"
      destination = "*"
      ports       = ["443"]
    }
    "allow-gateway-manager-inbound" = {
      priority    = 110
      direction   = "Inbound"
      protocol    = "Tcp"
      source      = "GatewayManager"
      destination = "*"
      ports       = ["443"]
    }
    "allow-azure-load-balancer-inbound" = {
      priority    = 120
      direction   = "Inbound"
      protocol    = "Tcp"
      source      = "AzureLoadBalancer"
      destination = "*"
      ports       = ["443"]
    }
    "allow-bastion-host-communication-inbound" = {
      priority    = 130
      direction   = "Inbound"
      protocol    = "*"
      source      = "VirtualNetwork"
      destination = "VirtualNetwork"
      ports       = ["8080", "5701"]
    }
    # --- Outbound --------------------------------------------------------------
    # Targets inside the VNet. 22/3389 = Microsoft's required AllowSshRdpOutbound
    # rule (kept although no VM is targeted: the docs say omitting any required
    # rule blocks the host's platform updates; owner decision 2026-12-04).
    # 443 = the AKS API private endpoint reached through native-client tunneling.
    # (8080/5701 below are Bastion's internal host-to-host ports, not targets.)
    "allow-targets-outbound" = {
      priority    = 100
      direction   = "Outbound"
      protocol    = "Tcp"
      source      = "*"
      destination = "VirtualNetwork"
      ports       = ["22", "3389", "443"]
    }
    "allow-azure-cloud-outbound" = {
      priority    = 110
      direction   = "Outbound"
      protocol    = "Tcp"
      source      = "*"
      destination = "AzureCloud"
      ports       = ["443"]
    }
    "allow-bastion-host-communication-outbound" = {
      priority    = 120
      direction   = "Outbound"
      protocol    = "*"
      source      = "VirtualNetwork"
      destination = "VirtualNetwork"
      ports       = ["8080", "5701"]
    }
    "allow-session-information-outbound" = {
      priority    = 130
      direction   = "Outbound"
      protocol    = "*"
      source      = "*"
      destination = "Internet"
      ports       = ["80"]
    }
  }
}

resource "azurerm_network_security_group" "this" {
  name                = "nsg-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
  # Rules are managed only as standalone azurerm_network_security_rule
  # resources. Never mix inline security_rule blocks with them.
}

resource "azurerm_network_security_rule" "this" {
  for_each = local.rules

  name                        = each.key
  priority                    = each.value.priority
  direction                   = each.value.direction
  access                      = "Allow"
  protocol                    = each.value.protocol
  source_port_range           = "*"
  destination_port_ranges     = each.value.ports
  source_address_prefix       = each.value.source
  destination_address_prefix  = each.value.destination
  resource_group_name         = var.resource_group_name
  network_security_group_name = azurerm_network_security_group.this.name
}

resource "azurerm_subnet_network_security_group_association" "this" {
  subnet_id                 = var.subnet_id
  network_security_group_id = azurerm_network_security_group.this.id

  # Attach only once every documented rule exists.
  depends_on = [azurerm_network_security_rule.this]
}

resource "azurerm_public_ip" "this" {
  name                = "pip-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard" # Bastion requires a Standard, static IP in the same region
  allocation_method   = "Static"
  tags                = var.tags
}

resource "azurerm_bastion_host" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard" # cheapest SKU with native-client, tunneling and IP connect support
  scale_units         = var.scale_units

  tunneling_enabled  = true # native client: az aks bastion tunnel / az network bastion tunnel
  ip_connect_enabled = true # tunnel to a private IP (e.g. PostgreSQL) without a VM

  # Not needed for this lab; kept off to keep the attack surface small.
  file_copy_enabled      = false
  shareable_link_enabled = false

  ip_configuration {
    name                 = "ipconfig"
    subnet_id            = var.subnet_id
    public_ip_address_id = azurerm_public_ip.this.id
  }

  tags = var.tags

  depends_on = [azurerm_subnet_network_security_group_association.this]
}
