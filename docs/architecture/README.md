# Architecture: decision status

The intended architecture is described in the [README](../../README.md). This page separates what has been decided from what still needs research. Decisions with lasting impact are recorded as ADRs in [`../decisions/`](../decisions/README.md).

## Approved

| Decision | Notes |
|---|---|
| Single-cluster scope. No management cluster, CAPZ or ASO | Supersedes an earlier multi-cluster design |
| Workload region `swedencentral`; state backend `northeurope` | West Europe rejects new tenants (2026-11-11). North Europe offered no general-purpose VM sizes to this subscription (2026-11-15). Sweden Central has the sizes and quota; AGC and Managed Redis are listed there. Checked with `az vm list-skus` (offered sizes and restrictions) and `az vm list-usage` (quota) per region before choosing |
| Cilium sandbox: 2× `Standard_D4als_v7` system nodes, `Standard_D2als_v7` jumpbox | Fits 10 vCPU quota exactly; meets AKS system-pool minimums |
| Private AKS API reached through an SSH local-forward tunnel to a lab jumpbox | No VPN Gateway, no public API, no run-command. Jumpbox is a reusable module (`terraform/modules/jumpbox`) |
| Phase 1: disposable private AKS with BYOCNI and upstream Cilium | **Done** (2026-11-17). Destroyed after wrap-up. Summary in [`docs/cilium/`](../cilium/README.md) |
| kube-proxy replacement on the BYOCNI sandbox | **Done.** AKS kube-proxy disabled through the preview `kubeProxyConfig` property with Terraform AzAPI (a `-preview` API version is required), plus Cilium `kubeProxyReplacement: "true"`. See the [sandbox README](../../terraform/environments/cilium-sandbox/README.md#kube-proxy-replacement-done) |
| Subscription: Pay-As-You-Go, budget alert `lab-monthly-100usd` | 10 regional vCPU quota; idle environments are stopped or destroyed |
| Phase 2: a new AKS cluster with Azure CNI Powered by Cilium | Cilium managed by AKS |
| Terraform for Azure resources and remote state | |
| Argo CD installed by Terraform, then self-managed through GitOps | Handover procedure still to be designed |
| Gateway API for ingress, TLS at the Gateway | |
| OpenTelemetry Astronomy Shop as the workload | Imported later into `app/astronomy-shop/` |

## Needs research or validation

| Topic | Question |
|---|---|
| Native routing | What the Azure underlay allows (not tested in Phase 1) |
| ACNS | Whether its observability and security features justify the cost on the platform cluster |
| Application Gateway for Containers | ALB Controller-managed or Terraform-managed |
| Messaging | Event Hubs Kafka endpoint compatibility and authentication for each Kafka client |
| Cache and database | Managed Redis and Flexible Server networking and authentication per client |
| Entra authentication | Which services' languages, SDKs and drivers support it |
| Observability backends | In-cluster vs Azure Monitor |
| Flag state on Kubernetes | Writable shared volume vs Git-managed |

The workload-side questions are analysed in the [service map's migration decisions](../astronomy-shop/service-map.md#migration-decisions).
