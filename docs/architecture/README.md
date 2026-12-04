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
| ASO manages workload identities, federated credentials and role assignments | **Done** (2026-12-04). The ASO controller's own identity is a Terraform-owned bootstrap exception, with ABAC-constrained delegation per scope and a custom role limited to Managed Redis access-policy assignments. ADR to be written |
| Managed data services: Managed Redis, PostgreSQL Flexible Server, Event Hubs (Kafka) | **Done** (2026-12-04). Private networking, Entra-only. PostgreSQL runs on `GP_Standard_D2ds_v5` because Sweden Central refused every burstable size that day (`RegionalAllocationFailed`); scale down to B1ms when capacity returns |
| Public routing: storefront only; operator UIs (flagd, Locust, Jaeger, Grafana) reached by port-forward | **Done** (2026-12-04). Upgrade path: a separate internal Gateway (internal load balancer, private DNS, SSO) |
| The shop runs without the AI stack and fraud-detection | Owner decision 2026-12-04 |

## Needs research or validation

| Topic | Question |
|---|---|
| WireGuard on the platform nodes | Kernel module on the node image; MTU with VXLAN inside WireGuard; what is and isn't encrypted, verified by capture |
| Messaging | OAUTHBEARER verified end to end for sarama (checkout) and Confluent.Kafka (accounting). Still open: checkout's upstream `acks=0` on Event Hubs (Microsoft recommends `1` or `all`), and idle-connection behaviour |
| Cache and database | PostgreSQL token lifetime vs long-lived pooled connections (observe beyond 60 minutes); `sslmode=require` vs `verify-full` |
| Observability backends | In-cluster Jaeger and Prometheus first; Azure Monitor deferred on cost |
| Flag state on Kubernetes | Writable shared volume vs Git-managed |
| Native routing | Not documented for AKS BYOCNI by Cilium; out of scope for now |

The workload-side questions are analysed in the [service map's migration decisions](../astronomy-shop/service-map.md#migration-decisions).
