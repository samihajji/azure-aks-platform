# Azure Cloud-Native Platform on AKS

A hands-on platform engineering project on Azure Kubernetes Service: **Cilium and eBPF networking, Terraform, GitOps with Argo CD, Microsoft Entra Workload ID, managed Azure services and OpenTelemetry**, built step by step and documented as it goes.

![Terraform](https://img.shields.io/badge/Terraform-azurerm%20%2B%20azapi-7B42BC?logo=terraform&logoColor=white)
![AKS](https://img.shields.io/badge/Azure-AKS%20(private)-0078D4?logo=microsoftazure&logoColor=white)
![Cilium](https://img.shields.io/badge/Cilium-1.20.4%20upstream-F8C517?logo=cilium&logoColor=black)
![eBPF](https://img.shields.io/badge/eBPF-kube--proxy%20free-FF6600)
![Status](https://img.shields.io/badge/Phase%201-complete-2EA043)
![License](https://img.shields.io/badge/license-Apache--2.0-blue)

> **Status (December 2026): Phase 1 and Phase 2 are complete; both environments are destroyed, the code is kept.** A private AKS cluster running self-managed upstream Cilium was built with Terraform, studied in eight hands-on stages, documented and then destroyed. Phase 2, the long-lived platform cluster, is being built on the same upstream Cilium foundation: its design is recorded in [ADRs](docs/decisions/README.md). On 2026-12-04 it was deployed and verified end to end: Argo CD managing everything in the cluster from Git, and the Astronomy Shop served publicly on managed Azure Redis, PostgreSQL and Event Hubs, with Microsoft Entra workload identities and no passwords. The environment was destroyed the same night to stop costs, and the code can redeploy it. How it's built: [docs/platform](docs/platform/README.md). This is a learning and portfolio project, not a production platform.

## In 30 seconds

- **Why:** before building a platform on a Kubernetes CNI, I wanted to understand what it does underneath. So Phase 1 built a disposable cluster with **Bring Your Own CNI** (nodes with no network plugin at all) and installed and operated **upstream Cilium** myself. The original plan was to switch to AKS-managed Cilium afterwards; with what the sandbox showed, the platform stays on upstream Cilium ([ADR 0002](docs/decisions/0002-byocni-upstream-cilium.md)).
- **How:** everything in **Terraform**. The cluster is **private**: no public API server and no public ingress. The only way in is an SSH tunnel through a jumpbox that accepts a single admin IP, with **Entra ID + Azure RBAC** for authentication.
- **What it proved:** how pods get networking, how VXLAN carries security identities between nodes, how Services work with and without kube-proxy, how identity-based and L7 policies are enforced, and how Hubble makes all of it visible.
- **Capstone:** AKS's kube-proxy was removed and **Cilium took over all Service handling in eBPF**, including socket-level load balancing, verified with before/after evidence and Cilium's connectivity test.

## Architecture

### 1. The Azure infrastructure

![Private AKS on Azure: the infrastructure](docs/diagrams/azure.png)

- **Private by default.** The API server is only reachable through a private endpoint inside the VNet. There's no public FQDN and no public ingress.
- **One way in:** an SSH tunnel to a jumpbox whose NSG allows port 22 from one admin `/32` only. kubectl talks to the private API through that tunnel, with TLS still fully verified.
- **Egress only** through the AKS load balancer. Terraform state lives in a separate, Entra-only storage account in another region.

### 2. Inside the cluster

![Inside the cluster: Kubernetes on AKS](docs/diagrams/kubernetes.png)

- An Azure-managed control plane and a two-node pool, with a Cilium agent on every node.
- Pods get IPs from `10.244.0.0/16` (one `/24` per node). Services get virtual IPs from `10.100.0.0/16`.
- **No kube-proxy:** every Service, from ClusterIP to NodePort, is implemented by Cilium in eBPF.

### 3. How a packet moves with Cilium and eBPF

![How a packet moves with Cilium + eBPF](docs/diagrams/cilium.png)

1. **Socket load balancing:** the Service IP is swapped for a real pod IP once, at `connect()`, before any packet exists.
2. **Policy by identity:** allow and deny decisions use label-based security identities, not IP addresses.
3. **VXLAN:** cross-node traffic is encapsulated, and the sender's identity travels inside the tunnel header.
4. **Hubble** records every flow with its verdict, identities, and HTTP and DNS details.

## What the lab showed

| # | Stage | Key finding |
|---|---|---|
| 1 | Private access and an empty CNI | BYOCNI nodes stay `NotReady` until a CNI exists, and AKS auto-repair reboots, reimages and redeploys them in the meantime. Install the CNI right away. |
| 2 | Install and pod datapath | Each pod gets a `/32` with the node's `cilium_host` as gateway. Pod ranges live in `CiliumNode`, and identities come from labels. |
| 3 | VXLAN on the wire | Captured with `tcpdump`: cross-node traffic is VXLAN between node IPs, and **the VNI carries the sender's security identity**. Same-node traffic isn't encapsulated. |
| 4 | Services alongside kube-proxy | Even with `kubeProxyReplacement=false`, Cilium translated pod → ClusterIP traffic in eBPF: the matching kube-proxy iptables rule counted **0 packets**. |
| 5 | Network policy | Kubernetes NetworkPolicy, DNS-aware `toFQDNs`, and L7 HTTP rules through Envoy: GET returns 200, POST returns 403. |
| 6 | Hubble and eBPF internals | Flows show where and why a packet was forwarded or dropped. BPF map contents match the CLI views exactly, and deleting a pod removes its entries on every node. |
| 7 | **Kube-proxy replacement** | See below. |
| 8 | Hubble UI | A service map and live flows, served inside the cluster and reached only by port-forward. |

### The capstone: replacing kube-proxy on AKS

Two owners had to change. **AKS** owns the kube-proxy DaemonSet; **I** own the Cilium installation.

1. Gave Cilium a direct path to the API server (its private FQDN), because the `kubernetes` ClusterIP can't bootstrap the component that implements it.
2. Disabled AKS-managed kube-proxy with Terraform **AzAPI**, since `azurerm` doesn't expose the setting. **The first apply "succeeded" but changed nothing:** the stable ARM API version silently dropped the preview-only property. Only a `-preview` API version worked. *A green `terraform apply` isn't evidence; the cluster's state is.*
3. Enabled `kubeProxyReplacement`, then flushed the iptables rules that kube-proxy leaves behind.
4. **Result:** NodePort, LoadBalancer, externalIPs and HostPort all moved into eBPF. The same `curl` that used to create a Service conntrack entry now created only a plain pod-to-pod one, because the backend was chosen at `connect()`. The application still saw the Service IP. Cilium's connectivity test passed (82 tests).

No performance claims are made anywhere in this repository; nothing was benchmarked.

## Engineering principles

- **Everything as code:** Terraform (`azurerm` plus `azapi` where needed), Helm values and Kubernetes manifests, all in this repo.
- **Private and least-privilege:** no public API or ingress, local Kubernetes accounts disabled, narrowly scoped role assignments (for example, the control-plane identity gets Network Contributor on the node subnet only).
- **Identity over secrets:** Entra ID tokens instead of static credentials, and Entra-only access to Terraform state (shared keys disabled).
- **Evidence over assumptions:** every finding was checked against captured command output and the official Cilium and Microsoft documentation.
- **Cost-aware:** right-sized VMs within a 10-vCPU quota, a monthly budget alert, clusters stopped when idle, and the sandbox destroyed when finished.

## Tech stack

| Area | Phase 1 (done) | Phase 2 (in progress) |
|---|---|---|
| Cloud | Azure (Sweden Central), Pay-As-You-Go | same |
| Infrastructure as code | Terraform: azurerm, azapi; remote state in Azure Storage | same |
| Kubernetes | Private AKS 1.36, BYOCNI | Private AKS 1.36, BYOCNI, 2 × D4as_v7 |
| Networking | Upstream Cilium 1.20.4: VXLAN, eBPF, kube-proxy replacement | Upstream Cilium 1.20.5: same, plus WireGuard encryption |
| Policy and L7 | NetworkPolicy, CiliumNetworkPolicy, Envoy | same, plus Gateway API on Cilium |
| Private API access | SSH jumpbox (admin `/32`) | Azure Bastion native-client tunnel |
| Observability | Hubble (CLI, Relay, UI) | Hubble, plus OpenTelemetry |
| Identity | Entra ID + Azure RBAC, kubelogin | plus Entra Workload ID, identities managed by Azure Service Operator |
| Delivery | Helm | Terraform on Day 0, then Argo CD (GitOps); ACR and GitHub Actions with OIDC |

## What's next: Phase 2

A **new**, long-lived private AKS cluster, again with **Bring Your Own CNI and upstream Cilium**: the sandbox taught how it works, and the platform builds on it. Keeping upstream Cilium keeps FQDN and L7 policy, Hubble and WireGuard without the separately billed ACNS add-on ([ADR 0002](docs/decisions/0002-byocni-upstream-cilium.md)).

| Area | Approach |
|---|---|
| Private API access | Azure Bastion native-client tunnel, Entra ID + Azure RBAC; no jumpbox, no IP allowlist ([ADR 0003](docs/decisions/0003-azure-bastion-native-client-access.md)) |
| GitOps | Terraform installs Cilium and Argo CD once; Argo CD then adopts and manages both from Git, and Terraform lets go with `removed` blocks ([ADR 0005](docs/decisions/0005-terraform-bootstrap-argocd-self-management.md)) |
| Ingress and TLS | Gateway API on Cilium, cert-manager (ACME DNS-01), ExternalDNS with Azure DNS. Application Gateway for Containers can't reach pods on BYOCNI ([ADR 0004](docs/decisions/0004-cilium-gateway-api-not-agc.md)) |
| Encryption | Cilium WireGuard between nodes (transport encryption, not a service mesh) |
| Workload identity | Microsoft Entra Workload ID; identities, federated credentials and role assignments managed by Azure Service Operator from Git |
| Managed data services | Azure Managed Redis and PostgreSQL Flexible Server first, Event Hubs (Kafka endpoint) next, each with Entra authentication |
| Observability | OpenTelemetry from the workload's own instrumentation, alongside Hubble |

<details>
<summary><b>Ownership boundary: Terraform vs Argo CD</b></summary>

| Owned by Terraform | Owned by Argo CD (after handover) | Owned by ASO (from Git) |
|---|---|---|
| Resource groups, networking, AKS, Bastion, ACR | All in-cluster configuration and add-ons, including Cilium | Workload managed identities |
| Managed data services, DNS zones | Argo CD itself | Their federated credentials |
| Bootstrap identities (the ASO controller, kubelet image pull) | The application workload | Their role assignments and access policies |
| Remote state; the Day-0 install of Cilium and Argo CD | | |

</details>

## Roadmap

| Step | Status |
|---|---|
| Workload analysis (service map and dependency inventory) | Documented |
| Repository scaffold | ✅ Done |
| Terraform remote-state bootstrap | ✅ Done |
| Phase 1: BYOCNI sandbox and Cilium experiments | ✅ Done |
| Phase 2 design (ADRs 0001–0006) | ✅ Done |
| Phase 2: private BYOCNI platform cluster, Bastion, ACR, DNS (Terraform `platform/infra`) | ✅ Deployed (2026-12-04) |
| Cilium 1.20.5 with kube-proxy replacement and WireGuard, verified by packet capture | ✅ Done |
| Argo CD bootstrap and self-management handover | ✅ Done (Terraform bootstrap state empty) |
| Ingress, TLS and DNS (Cilium Gateway API, cert-manager DNS-01, ExternalDNS, all on Workload ID) | ✅ Done |
| ASO-managed workload identities; GitHub Actions builds and pushes images with OIDC | ✅ Done |
| Application deployment (Argo CD; operator UIs blocked on the public route) | ✅ Done (2026-12-04) |
| Managed Redis, PostgreSQL and Event Hubs with Entra-only auth | ✅ Done (2026-12-04) |
| Network policies and observability | Planned |

## Workload: OpenTelemetry Astronomy Shop

The workload is the [OpenTelemetry Demo](https://github.com/open-telemetry/opentelemetry-demo) ("Astronomy Shop"): a polyglot microservice web shop, instrumented with OpenTelemetry, with built-in load generation and feature-flag-driven failure scenarios. It's developed by the OpenTelemetry community. This project uses it as a workload and doesn't claim authorship.

Its source is imported into `app/astronomy-shop/` (upstream tag 3.1.0, `git subtree --squash`, provenance kept). Its in-cluster dependencies now run as managed Azure services, all private and with Microsoft Entra-only authentication:

- Valkey → Azure Managed Redis (cart, access policy assignment)
- the local PostgreSQL container → Azure Database for PostgreSQL Flexible Server (product-catalog and accounting, one Entra role each)
- Apache Kafka → Azure Event Hubs, Kafka endpoint with OAUTHBEARER (checkout produces, accounting consumes)

Each change was made in the service's own language (.NET, Go) with its Azure SDK, opt-in by environment variable so upstream behaviour is unchanged by default, with unit tests for cart, product-catalog and checkout (accounting has no upstream test project). Each service runs on its own ServiceAccount and Entra identity, created by ASO from Git. The AI stack and fraud-detection aren't deployed.

- [Overview](docs/astronomy-shop/overview.md): what the shop does and why it suits this platform
- [Service map](docs/astronomy-shop/service-map.md): every component, its interfaces, dependencies and configuration, plus the open migration decisions

## Go deeper

Each of these pages stands on its own:

1. **[Cilium lab summary](docs/cilium/README.md):** the eight stages, what each one showed, and the lessons to know before trying it yourself.
2. **[Sandbox Terraform and runbook](terraform/environments/cilium-sandbox/README.md):** deploying the cluster, private API access over SSH, installing Cilium on BYOCNI, and the step-by-step kube-proxy replacement.
3. **[Terraform overview](terraform/README.md):** the remote-state bootstrap, the modules (AKS BYOCNI, Bastion, jumpbox) and the environments.
4. **[Architecture decisions](docs/architecture/README.md):** what's decided, why (including the region choice), and what's still open.
5. **Run it yourself:** [Cilium Helm values](docs/cilium/helm/values-1.20.4-byocni.yaml) and [test manifests](docs/cilium/manifests/).

<details>
<summary><b>Repository layout</b></summary>

```text
.github/workflows/   CI: build, test and push the modified shop services
app/                 Application source: app/astronomy-shop/ (upstream 3.1.0), app/postgres/
argocd/              Argo CD root application, applications, values, manifests, identity chart
terraform/
  bootstrap/
    state-storage/   Remote-state backend (Entra-only storage account in North Europe)
  modules/
    aks-byocni/      Private BYOCNI AKS with kube-proxy disabled (Phase 2)
    bastion/         Azure Bastion with native-client tunneling (Phase 2)
    jumpbox/         SSH jumpbox (NSG on the NIC, admin /32 only; Phase 1)
  environments/
    cilium-sandbox/  Phase 1 disposable cluster, with its runbook
    platform/        Phase 2 platform cluster: infra/ (Azure), bootstrap/ (Day 0, handed over)
docs/
  diagrams/          Overview diagrams (Azure, Kubernetes, Cilium)
  architecture/      Decision status
  decisions/         Architecture decision records
  cilium/            Phase 1 summary, Cilium Helm values and test manifests
  astronomy-shop/    Workload analysis
scripts/             Helper scripts (planned)
```

Directories marked *planned* appear when they get their first content.

</details>

## Licence

Unless otherwise indicated, original project materials are licensed under the [Apache License 2.0](LICENSE). The Astronomy Shop application retains its upstream licensing and notices. The diagrams use the Cilium logo from the [CNCF artwork repository](https://github.com/cncf/artwork) and the Hubble logo from [cilium/hubble](https://github.com/cilium/hubble) (Apache-2.0); both are trademarks of their respective owners.
