# Terraform

Azure infrastructure for the project. The remote-state bootstrap, the jumpbox module and the Phase 1 sandbox are implemented. The Phase 2 platform environment is planned.

## Layout

| Directory | Purpose |
|---|---|
| [`bootstrap/state-storage/`](bootstrap/state-storage/) | The remote-state backend, created first: an Entra-only storage account in North Europe (shared keys off, versioning, soft delete, delete lock). State is reached with Azure AD auth and the *Storage Blob Data Contributor* role; subscription Owner alone isn't data-plane access |
| [`modules/jumpbox/`](modules/jumpbox/) | Reusable SSH jumpbox: static public IP, NSG on the NIC allowing SSH only from one admin `/32`, Ubuntu 24.04 with Trusted Launch |
| `environments/cilium-sandbox/` | Phase 1: disposable private AKS cluster with BYOCNI, plus the AzAPI patch that disables AKS kube-proxy ([README and runbook](environments/cilium-sandbox/README.md)) |
| `environments/platform/` | Phase 2: the platform cluster on Azure CNI Powered by Cilium (planned, [README](environments/platform/README.md)) |

## Ownership

- **Terraform owns Azure resources:**
  - resource groups, networking, AKS
  - managed identities and federated credentials
  - managed data services, DNS zones
  - the initial Argo CD installation
- **In-cluster state belongs to Argo CD** after the handover. See [`argocd/`](../argocd/README.md).

## Conventions

- State is never committed. `.terraform.lock.hcl` files are committed.
- Real `*.tfvars` values are never committed. Sanitised `*.tfvars.example` files are. Saved plans (`tfplan`) are never committed either: they can contain sensitive values.
- Providers: `azurerm` for everything it supports; `azapi` only for properties azurerm doesn't expose (here, the preview `kubeProxyConfig`).
- No `terraform apply` or `destroy` without a reviewed plan.
