# 0002. Platform networking: BYOCNI with upstream Cilium

- **Status:** accepted. Supersedes the earlier direction "Phase 2 uses Azure CNI Powered by Cilium".
- **Date:** 2026-11-29

## Context

Phase 1 ran upstream Cilium on an AKS cluster created with Bring Your Own CNI and studied it in depth. The earlier plan was to rely on AKS-managed Cilium (Azure CNI Powered by Cilium) for the platform. With managed Cilium, FQDN filtering, L7 policy and flow observability come through Advanced Container Networking Services (ACNS), which is billed separately, and the Cilium configuration belongs to AKS.

## Decision

The platform cluster also uses **BYOCNI** (`network_plugin = "none"`) with **upstream Cilium 1.20.5**, configured from a reviewed values file:

- cluster-pool IPAM `10.244.0.0/16` (equal to the AKS `pod_cidr`), VXLAN tunnelling
- kube-proxy replacement, with the AKS-managed kube-proxy disabled through the AKS preview API
- WireGuard transparent encryption (its ADR is written with that milestone; see the [index](README.md#index))
- cilium-envoy for L7 policy and Gateway API, Hubble with Relay and UI
- Kubernetes **1.36.5**: Cilium 1.20 e2e-tests 1.33–1.36. AKS also offers 1.37, which Cilium 1.20 doesn't list

ACNS isn't used.

## Consequences

- **Support boundary:** Microsoft doesn't support CNI-related issues on BYOCNI clusters. Cilium is self-supported.
- **Preview dependency:** disabling AKS kube-proxy needs the `KubeProxyConfigurationPreview` feature and a `-preview` managedClusters API version. As of 2026-11-30 the property is in `2026-09-02-preview` and absent from stable `2026-09-01`.
- **No Application Gateway for Containers:** AGC proxies directly to pod IPs and supports only Azure CNI and Azure CNI Overlay ([ADR 0004](0004-cilium-gateway-api-not-agc.md)).
- **No native routing:** Cilium's AKS BYOCNI requirements document encapsulation with cluster-pool IPAM, and its Azure IPAM mode is "designed for non-AKS self-managed clusters".
- **Cilium upgrades are ours:** they go through Git and Argo CD ([ADR 0005](0005-terraform-bootstrap-argocd-self-management.md)).

## Evidence

- Cilium 1.20.5 docs: `installation/requirements-aks.rst`, `network/concepts/ipam/azure.rst`, `network/kubernetes/requirements.rst`.
- Microsoft Learn: *Configure kube-proxy in AKS (Preview)*; azure-rest-api-specs `aks/preview/2026-09-02-preview/managedClusters.json` vs `aks/stable/2026-09-01`.
- Phase 1 findings: [`docs/cilium/README.md`](../cilium/README.md).
