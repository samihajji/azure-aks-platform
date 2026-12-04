# Architecture: decision status

The intended architecture is described in the [README](../../README.md). This page separates what has been decided from what still needs research. Decisions with lasting impact are recorded as ADRs in [`../decisions/`](../decisions/README.md).

## Approved

| Decision | Notes |
|---|---|
| Single-cluster scope. No management cluster or CAPZ | Supersedes an earlier multi-cluster design |
| Workload region `swedencentral`; state backend `northeurope` | West Europe rejects new tenants (2026-11-11). North Europe offered no general-purpose VM sizes to this subscription (2026-11-15). Sweden Central has the sizes and quota. Checked with `az vm list-skus` (offered sizes and restrictions) and `az vm list-usage` (quota) per region before choosing |
| Subscription: Pay-As-You-Go, budget alert `lab-monthly-100usd` | 10 regional vCPU quota; idle environments are stopped or destroyed |
| Terraform for Azure resources and remote state | |
| Phase 1: disposable private AKS with BYOCNI and upstream Cilium | **Done** (2026-11-17). Destroyed after wrap-up. Summary in [`docs/cilium/`](../cilium/README.md) |
| kube-proxy replacement on the BYOCNI sandbox | **Done.** AKS kube-proxy disabled through the preview `kubeProxyConfig` property with Terraform AzAPI (a `-preview` API version is required), plus Cilium `kubeProxyReplacement: "true"`. See the [sandbox README](../../terraform/environments/cilium-sandbox/README.md#kube-proxy-replacement-done) |
| Workload: OpenTelemetry Astronomy Shop 3.1.0, community Helm chart | [ADR 0001](../decisions/0001-workload-astronomy-shop.md) |
| Phase 2 networking: BYOCNI with upstream Cilium 1.20.5 (KPR, WireGuard, Hubble); no ACNS | [ADR 0002](../decisions/0002-byocni-upstream-cilium.md). Supersedes "Azure CNI Powered by Cilium" |
| Private API access through Azure Bastion (Standard, native-client tunneling) | [ADR 0003](../decisions/0003-azure-bastion-native-client-access.md). Replaces the jumpbox for Phase 2 |
| Ingress: Gateway API on Cilium's implementation, TLS at the Gateway | [ADR 0004](../decisions/0004-cilium-gateway-api-not-agc.md). Application Gateway for Containers isn't used: it can't reach pods on BYOCNI |
| Terraform Day 0 (two roots), then Argo CD self-management; Terraform gives up ownership with `removed` blocks | [ADR 0005](../decisions/0005-terraform-bootstrap-argocd-self-management.md) |
| Nodes: 2 × `Standard_D4as_v7` (16 GiB), manual upgrades | [ADR 0006](../decisions/0006-node-sizing-and-quota.md) |
| ASO manages workload identities, federated credentials and role assignments | Owner decision 2026-11-29. The ASO controller's own identity is a Terraform-owned bootstrap exception. ADR to be written with the milestone |
| Managed data services: Redis and PostgreSQL first, Event Hubs as a stretch goal | Each change is guided by the service's client library and tests |

## Needs research or validation

| Topic | Question |
|---|---|
| Gateway Service health probes | Which port the Azure load balancer probes once kube-proxy is gone (Cilium offers `kubeProxyReplacementHealthzBindAddr`) |
| WireGuard on the platform nodes | Kernel module on the node image; MTU with VXLAN inside WireGuard; what is and isn't encrypted, verified by capture |
| ASO least privilege | Least role that can write the Managed Redis access-policy assignment; the ABAC condition for delegated role assignments |
| Messaging | Event Hubs Kafka endpoint behaviour and OAUTHBEARER for each Kafka client (sarama, Confluent.Kafka, kafka-clients) |
| Cache and database | Managed Redis clustering policy for StackExchange.Redis; PostgreSQL token lifetime vs pooled connections |
| Observability backends | In-cluster Jaeger and Prometheus first; Azure Monitor deferred on cost |
| Flag state on Kubernetes | Writable shared volume vs Git-managed |
| Native routing | Not documented for AKS BYOCNI by Cilium; out of scope for now |

The workload-side questions are analysed in the [service map's migration decisions](../astronomy-shop/service-map.md#migration-decisions).
