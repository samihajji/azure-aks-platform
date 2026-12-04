# Terraform

Azure infrastructure for the project. The remote-state bootstrap, the jumpbox module and the Phase 1 sandbox are implemented. Phase 2's `platform/infra` root and its `aks-byocni` and `bastion` modules were deployed and verified on 2026-12-04 and destroyed the same night; the code is kept to redeploy.

## Layout

| Directory | Purpose |
|---|---|
| [`bootstrap/state-storage/`](bootstrap/state-storage/) | The remote-state backend, created first: an Entra-only storage account in North Europe (shared keys off, versioning, soft delete, delete lock). State is reached with Azure AD auth and the *Storage Blob Data Contributor* role; subscription Owner alone isn't data-plane access |
| [`modules/aks-byocni/`](modules/aks-byocni/) | Phase 2: private AKS with Bring Your Own CNI, control-plane identity scoped to the node subnet, OIDC issuer and Workload ID, and the AzAPI preview patch that disables AKS kube-proxy |
| [`modules/bastion/`](modules/bastion/) | Phase 2: Azure Bastion Standard with native-client tunneling and IP connect, plus the documented NSG rule set on `AzureBastionSubnet` |
| [`modules/jumpbox/`](modules/jumpbox/) | Phase 1: SSH jumpbox (static public IP, NSG on the NIC allowing SSH only from one admin `/32`, Ubuntu 24.04 with Trusted Launch). Not used by Phase 2 |
| `environments/cilium-sandbox/` | Phase 1: disposable private AKS cluster with BYOCNI, plus the AzAPI patch that disables AKS kube-proxy ([README and runbook](environments/cilium-sandbox/README.md)) |
| `environments/platform/` | Phase 2: the platform cluster, BYOCNI with upstream Cilium. Two roots: `infra/` (Azure resources) and `bootstrap/` (Day-0 install, handed over to Argo CD; empty). [README and runbook](environments/platform/README.md) |

## Ownership

- **Terraform owns Azure resources:**
  - resource groups, networking, AKS, Bastion, ACR
  - managed data services, DNS zones
  - bootstrap identities only: the ASO controller identity, the kubelet's image pull, and later a plan-only CI identity (not written yet)
  - the Day-0 install of Cilium and Argo CD (`platform/bootstrap`), given up with `removed` blocks after Argo CD adopts it ([ADR 0005](../docs/decisions/0005-terraform-bootstrap-argocd-self-management.md))
- **Workload identities belong to ASO**, declared in Git and reconciled by Argo CD.
- **In-cluster state belongs to Argo CD** after the handover. See [`argocd/`](../argocd/README.md).

## Conventions

- State is never committed. `.terraform.lock.hcl` files are committed.
- Real `*.tfvars` values are never committed. Sanitised `*.tfvars.example` files are. Saved plans (`tfplan`) are never committed either: they can contain sensitive values.
- Providers: `azurerm` for everything it supports; `azapi` only for properties azurerm doesn't expose (here, the preview `kubeProxyConfig`), after checking that the property exists in the chosen API version.
- Resource providers are registered explicitly by the operator (`resource_provider_registrations = "none"` in the Phase 2 roots), not as a side effect of `apply`.
- No `terraform apply` or `destroy` without a reviewed plan.
