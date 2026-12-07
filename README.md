# Azure Cloud-Native Platform on AKS

A hands-on platform engineering project on Azure Kubernetes Service: **Cilium and eBPF networking, Terraform, GitOps with Argo CD, Microsoft Entra Workload ID, managed Azure services and OpenTelemetry**, built step by step and documented as it goes.

![Terraform](https://img.shields.io/badge/Terraform-azurerm%20%2B%20azapi-7B42BC?logo=terraform&logoColor=white)
![AKS](https://img.shields.io/badge/Azure-AKS%20(private)-0078D4?logo=microsoftazure&logoColor=white)
![Cilium](https://img.shields.io/badge/Cilium-1.20%20upstream-F8C517?logo=cilium&logoColor=black)
![eBPF](https://img.shields.io/badge/eBPF-kube--proxy%20free-FF6600)
![Argo CD](https://img.shields.io/badge/GitOps-Argo%20CD-EF7B4D?logo=argo&logoColor=white)
![Workload ID](https://img.shields.io/badge/Entra-Workload%20ID%2C%20no%20secrets-0078D4?logo=microsoftazure&logoColor=white)
![Status](https://img.shields.io/badge/Phase%201%20%2B%202-complete-2EA043)
![License](https://img.shields.io/badge/license-Apache--2.0-blue)

> **Status (December 2026): both phases are complete; both environments are destroyed, and the code is kept.**
> - **Phase 1:** a private AKS cluster running self-managed upstream Cilium was built with Terraform, studied in eight hands-on stages, documented and destroyed.
> - **Phase 2:** the platform was built on that same foundation and was deployed and verified end to end on 2026-12-04. Argo CD managed everything in the cluster from Git, and the Astronomy Shop was served publicly on managed Azure Redis, PostgreSQL and Event Hubs, with one Microsoft Entra workload identity per service and no passwords anywhere. It was destroyed the same night to stop costs, and the code can redeploy it.
>
> This is a learning and portfolio project, not a production platform.

## In 30 seconds

- **Why:** before building a platform on a Kubernetes CNI, I wanted to understand what it does underneath. So Phase 1 built a disposable cluster with **Bring Your Own CNI** (nodes with no network plugin at all) and installed and operated **upstream Cilium** myself. The original plan was to switch to AKS-managed Cilium afterwards; with what the sandbox showed, the platform stays on upstream Cilium ([ADR 0002](docs/decisions/0002-byocni-upstream-cilium.md)).
- **Phase 1, the sandbox:** everything in **Terraform**, and **private**: no public API server and no public ingress, with an SSH jumpbox and **Entra ID + Azure RBAC** as the only way in. It showed how pods get networking, how VXLAN carries security identities, how Services work with and without kube-proxy, and how identity-based and L7 policies are enforced. The capstone removed AKS's kube-proxy so that **Cilium handles every Service in eBPF**.
- **Phase 2, the platform:**
  - A private AKS cluster with **Cilium as CNI, encryption (WireGuard) and Gateway API ingress**, reached only through Azure Bastion.
  - **Terraform installs Day 0 once, then hands the cluster to Argo CD.**
  - Every workload gets its **own Entra identity created by Azure Service Operator from Git**.
  - A secretless **GitHub Actions → ACR → Git → Argo CD** delivery path.
  - The shop runs on managed Redis, PostgreSQL and Event Hubs. [See Phase 2 ↓](#phase-2-the-platform)

## Phase 1: the Cilium sandbox

The sandbox's architecture, as built in Phase 1 (jumpbox access, upstream Cilium 1.20.4).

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

### What the sandbox showed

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

#### The capstone: replacing kube-proxy on AKS

Two owners had to change. **AKS** owns the kube-proxy DaemonSet; **I** own the Cilium installation.

1. Gave Cilium a direct path to the API server (its private FQDN), because the `kubernetes` ClusterIP can't bootstrap the component that implements it.
2. Disabled AKS-managed kube-proxy with Terraform **AzAPI**, since `azurerm` doesn't expose the setting. **The first apply "succeeded" but changed nothing:** the stable ARM API version silently dropped the preview-only property. Only a `-preview` API version worked. *A green `terraform apply` isn't evidence; the cluster's state is.*
3. Enabled `kubeProxyReplacement`, then flushed the iptables rules that kube-proxy leaves behind.
4. **Result:** NodePort, LoadBalancer, externalIPs and HostPort all moved into eBPF. The same `curl` that used to create a Service conntrack entry now created only a plain pod-to-pod one, because the backend was chosen at `connect()`. The application still saw the Service IP. Cilium's connectivity test passed (82 tests).

No performance claims are made anywhere in this repository; nothing was benchmarked.

## Phase 2: the platform

The sandbox taught how upstream Cilium works on BYOCNI. The platform builds on that same foundation: a new private AKS cluster, again with **Bring Your Own CNI and upstream Cilium 1.20.5**. Keeping upstream Cilium keeps FQDN and L7 policy, Hubble and WireGuard, without the separately billed ACNS add-on ([ADR 0002](docs/decisions/0002-byocni-upstream-cilium.md)). On 2026-12-04 it was deployed, verified end to end, and destroyed the same night. The full explanation is in **[how the platform is built](docs/platform/README.md)**.

### 1. The platform at a glance

![The Azure AKS platform: Terraform, CI/CD, the cluster and the managed data services](docs/diagrams/platform-overview.png)

- **Private by default:** no public API server. Azure Bastion's native-client tunnel, with Entra ID and Azure RBAC, is the only way to it ([ADR 0003](docs/decisions/0003-azure-bastion-native-client-access.md)).
- **Cilium does the networking and the ingress:**
  - kube-proxy is fully replaced by eBPF, and WireGuard encrypts pod traffic between nodes (VXLAN inside WireGuard, verified by capture).
  - Cilium also implements **Gateway API as its own controller**: one shared Gateway, TLS terminated in Cilium's Envoy, behind an Azure load balancer. Application Gateway for Containers can't reach pods on a BYOCNI overlay ([ADR 0004](docs/decisions/0004-cilium-gateway-api-not-agc.md)).
- **TLS and DNS on autopilot:** cert-manager solves DNS-01 against Azure DNS for a Let's Encrypt wildcard certificate, and ExternalDNS writes the A records from the HTTPRoutes.
- **The public route serves the storefront only.** The shop's operator UIs (the feature-flag UI that can inject failures, the load generator, Jaeger, Grafana) redirect to the home page, and operators reach them privately through Bastion.
- **Managed data services, all private:** Azure Managed Redis and Event Hubs through private endpoints, PostgreSQL Flexible Server inside the VNet. Access keys, SAS and passwords are switched off.

### 2. Day 0 → GitOps: Terraform hands the cluster to Argo CD

![Day 0 to GitOps: Terraform installs, Argo CD adopts, Terraform lets go](docs/diagrams/platform-day0-handover.png)

Argo CD can't install itself, and nothing runs on a cluster without a CNI, so Terraform installs Cilium, Argo CD and the root Application **once**. Argo CD then adopts them from the **same values files** in Git, and Terraform lets go with `removed { destroy = false }`, which leaves its bootstrap state empty and the cluster untouched ([ADR 0005](docs/decisions/0005-terraform-bootstrap-argocd-self-management.md)). From then on, every change, including to Argo CD itself, goes through Git.

### 3. CI/CD supply chain: from a commit to a running pod, with no secrets

![CI/CD supply chain: GitHub Actions builds and publishes, Git promotes, Argo CD deploys](docs/diagrams/platform-cicd-supply-chain.png)

- GitHub Actions builds only the services that changed.
- It logs in to Azure with **OIDC** as an identity that can push images and nothing else, and tags every image with its git SHA.
- Promotion is a reviewed Git change; Argo CD deploys it.
- A scheduled, read-only Terraform drift check is written and documented, but left inactive.

### 4. One Entra identity per workload, created by ASO

![Workload identity with ASO: each workload's identity and exactly what it can reach](docs/diagrams/platform-workload-identities.png)

- **Declared in Git:** each workload's identity, its federated credential and its access, created in Azure by **Azure Service Operator**. ASO's own identity is the only one Terraform creates, and it can grant only the roles Terraform lists.
- **No secret reaches the pod:** it gets an Entra token from its projected ServiceAccount token, plus `AZURE_CLIENT_ID` from a ConfigMap.
- **Code changes:** the shop's services were changed in .NET and Go to authenticate to Redis, PostgreSQL and Kafka-on-Event Hubs with those tokens.

### What the platform showed

| Area | Key finding |
|---|---|
| Handover | Adoption is a no-op only if both tools render identically. Terraform's Helm provider and Argo CD use different Helm versions and rendered one Cilium flag differently (one Cilium rollout). Deleting the Cilium Application on purpose left Cilium running, because platform apps have no deletion finalizer. |
| Load balancer without kube-proxy | The Azure load balancer probes the Gateway's NodePorts over TCP, which Cilium serves in eBPF, so no kube-proxy health endpoint was needed. |
| Public route | Encoded and double-slash variants of blocked paths were still redirected: Cilium's Envoy normalises paths before matching. |
| Workload ID | The AKS webhook injects the token and tenant, and keeps an `AZURE_CLIENT_ID` already set from a ConfigMap, so ServiceAccounts need no annotation. |
| GitHub OIDC | The first login failed (`AADSTS700213`): this repository issues ID-based token subjects, not `repo:owner/name`. Read the real token, not the docs example. |
| Helm chart assumptions | The shop's chart puts every component on one ServiceAccount, which would mean one identity for all. So each service that needs its own identity is a separate release of the same chart. |
| Capacity | Sweden Central refused the smallest PostgreSQL sizes that night, even zone by zone (`RegionalAllocationFailed`), while quota and SKU listings said yes. PostgreSQL started on General Purpose instead. |
| Proof | Jaeger traces showed calls landing on the managed Redis, PostgreSQL and Event Hubs hosts, and real orders were written to PostgreSQL. |
| Teardown | Teardown follows ownership: ASO deleted its own identities while the cluster was still up, then Terraform destroyed the rest. A PostgreSQL admin that owns the schema can't be dropped, but the server deletion removes it anyway. |

<details>
<summary><b>Ownership boundary: Terraform vs Argo CD</b></summary>

| Owned by Terraform | Owned by Argo CD (after handover) | Owned by ASO (from Git) |
|---|---|---|
| Resource groups, networking, AKS, Bastion, ACR | All in-cluster configuration and add-ons, including Cilium | Workload managed identities |
| Managed data services, DNS zones | Argo CD itself | Their federated credentials |
| Bootstrap identities (the ASO controller, kubelet image pull) | The application workload | Their role assignments and access policies |
| Remote state; the Day-0 install of Cilium and Argo CD | | |

</details>

## Engineering principles

- **Everything as code:** Terraform (`azurerm` plus `azapi` where needed), Helm values and Kubernetes manifests, all in this repo.
- **Private and least-privilege:** no public API or ingress, local Kubernetes accounts disabled, narrowly scoped role assignments (for example, the control-plane identity gets Network Contributor on the node subnet only).
- **Identity over secrets:** Entra ID tokens instead of static credentials everywhere: people, CI, every workload, and Terraform state (shared keys disabled).
- **Evidence over assumptions:** every finding was checked against captured command output and the official Cilium and Microsoft documentation.
- **Cost-aware:** right-sized VMs within a 10-vCPU quota, a monthly budget alert, clusters stopped when idle, and each environment destroyed when finished.

## Tech stack

| Area | Phase 1 (done) | Phase 2 (done) |
|---|---|---|
| Cloud | Azure (Sweden Central), Pay-As-You-Go | same |
| Infrastructure as code | Terraform: azurerm, azapi; remote state in Azure Storage | same |
| Kubernetes | Private AKS 1.36, BYOCNI | Private AKS 1.36, BYOCNI, 2 × D4as_v7 |
| Networking | Upstream Cilium 1.20.4: VXLAN, eBPF, kube-proxy replacement | Upstream Cilium 1.20.5: same, plus WireGuard encryption |
| Policy and L7 | NetworkPolicy, CiliumNetworkPolicy, Envoy | same, plus Gateway API on Cilium |
| Private API access | SSH jumpbox (admin `/32`) | Azure Bastion native-client tunnel |
| Observability | Hubble (CLI, Relay, UI) | Hubble, plus OpenTelemetry (collector, Jaeger, Prometheus, Grafana) |
| Identity | Entra ID + Azure RBAC, kubelogin | plus Entra Workload ID, identities managed by Azure Service Operator |
| Data services | in-cluster | Azure Managed Redis, PostgreSQL Flexible Server, Event Hubs (Kafka), all private and Entra-only |
| Delivery | Helm | Terraform on Day 0, then Argo CD (GitOps); ACR and GitHub Actions with OIDC |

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
| Observability: OpenTelemetry collector, Jaeger, Prometheus, Grafana (operator access only) | ✅ Done |
| Scheduled Terraform drift detection (GitHub Actions, read-only plan) | Documented, inactive |
| Cilium network policies for the platform | Not done before the teardown |
| Phase 2 environment destroyed; state backend kept, code redeploys it | ✅ Done (2026-12-04) |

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

1. **[How the platform is built](docs/platform/README.md):** the Phase 2 guide. Conventions, both Terraform roots, the Day-0 handover, Cilium and Gateway API, ingress and egress, identities end to end, CI/CD, lessons, cost, and how to bring it back.
2. **[Platform Terraform and runbook](terraform/environments/platform/README.md):** deploying the platform, Bastion access, Day 0, the database setup, drift detection and daily operations.
3. **[Argo CD layout](argocd/README.md):** the root Application, sync waves, values files, and how operators reach the shop's admin UIs.
4. **[Architecture decisions](docs/decisions/README.md)** and **[decision status](docs/architecture/README.md):** what's decided, why (including the region choice), and what's still open.
5. **[Cilium lab summary](docs/cilium/README.md):** Phase 1's eight stages, what each one showed, and the lessons to know before trying it yourself.
6. **[Sandbox Terraform and runbook](terraform/environments/cilium-sandbox/README.md):** deploying the sandbox, private API access over SSH, installing Cilium on BYOCNI, and the step-by-step kube-proxy replacement.
7. **[Terraform overview](terraform/README.md):** the remote-state bootstrap, the modules (AKS BYOCNI, Bastion, jumpbox) and the environments.
8. **Run it yourself:** [Cilium Helm values](docs/cilium/helm/values-1.20.4-byocni.yaml) and [test manifests](docs/cilium/manifests/) from Phase 1, and the platform's [Argo CD values](argocd/values/).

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
  diagrams/          Phase 1 (Azure, Kubernetes, Cilium) and Phase 2 (platform, handover, CI/CD, identities)
  platform/          Phase 2 guide: how the platform is built
  architecture/      Decision status
  decisions/         Architecture decision records
  cilium/            Phase 1 summary, Cilium Helm values and test manifests
  astronomy-shop/    Workload analysis
```

</details>

## Licence

Unless otherwise indicated, original project materials are licensed under the [Apache License 2.0](LICENSE). The Astronomy Shop application retains its upstream licensing and notices. The diagrams use the Cilium, Argo, cert-manager and OpenTelemetry logos from the [CNCF artwork repository](https://github.com/cncf/artwork), the Hubble logo from [cilium/hubble](https://github.com/cilium/hubble) (Apache-2.0), the Microsoft Azure architecture icons, the HashiCorp Terraform logo, and the GitHub, GitHub Actions and Docker marks. All are trademarks of their respective owners.
