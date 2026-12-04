# 0003. Private API access: Azure Bastion native-client tunneling

- **Status:** accepted. Replaces the Phase 1 self-managed SSH jumpbox for the platform cluster.
- **Date:** 2026-11-29

## Context

The AKS API server stays private, with no public FQDN and no run-command. Phase 1 reached it through a Linux jumpbox, an SSH local forward, and an NSG rule for the operator's current public `/32`. That meant a VM to patch, an sshd to harden, an NSG to update whenever the home IP changed, and 2 of the 10 regional vCPUs.

## Decision

Use **Azure Bastion, Standard SKU**, owned by Terraform (`terraform/modules/bastion`):

- **Native-client tunneling and IP-based connection enabled.**
- **Operator workflow:**
  1. `az aks get-credentials` into a dedicated kubeconfig.
  2. `kubelogin convert-kubeconfig -l azurecli`.
  3. `az aks bastion tunnel --kubeconfig-path <file> --port <p>` (Azure CLI `aks-preview` extension). This runs `az network bastion tunnel --target-resource-id <cluster> --resource-port 443`, points the kubeconfig at `https://localhost:<p>/` and sets `tls-server-name` to the private FQDN, so TLS verification stays intact.
- **No `--admin`:** local accounts are disabled, and authentication stays Entra ID with Azure RBAC.
- **NSG:** the documented Bastion rule set on `AzureBastionSubnet` (/26). Inbound 443 is open to `Internet`, with access controlled by Entra sign-in and RBAC rather than a source-IP list.
- **AKS-managed Bastion not used:** `az aks bastion enable` would create Bastion outside Terraform.

## Consequences

- **Cost:** about **$0.29/hour** in Sweden Central (2026-11-29), around $7 a day, and Bastion can't be stopped. Terraform's `enable_bastion` removes and recreates it. Against this, it uses 0 vCPU of quota and leaves no VM to maintain.
- **Maturity:** Microsoft Learn's AKS private-cluster page labels Bastion connectivity *preview*. The CLI reference marks `az aks bastion tunnel` GA inside the `aks-preview` extension. Fallback: `az network bastion tunnel` plus a manual kubeconfig edit, which works the same way.
- **IP connect:** lets operators reach private PaaS endpoints (for example PostgreSQL on 5432) without a VM.
- **Home IP changes:** need no infrastructure change.

## Evidence

- Microsoft Learn: *Connect to AKS private cluster by using Azure Bastion*; *Configure Bastion for native client connections*; *Configure NSG rules for Azure Bastion*; *Establish network connectivity to a private AKS cluster*.
- `Azure/azure-cli-extensions`: `src/aks-preview/azext_aks_preview/bastion/bastion.py` (`aks_bastion_set_kubeconfig`, `_aks_bastion_launch_tunnel`).
- Azure Retail Prices API, Sweden Central, *Azure Bastion Standard Gateway*.
