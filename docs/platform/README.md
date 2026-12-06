# The platform (Phase 2): how it is built

This page explains the **platform codebase** of this repository: the Terraform, the Argo CD configuration, the identity model, the CI pipeline and the conventions that tie them together. It covers the private AKS cluster with upstream Cilium, the GitOps handover, ingress, the managed Azure data services and Microsoft Entra Workload ID. It does **not** explain the Astronomy Shop's own application code, which belongs to the OpenTelemetry project.

> **Status: built, verified, then destroyed (2026-12-04).**
> Everything on this page was deployed and verified on **2026-12-04**: the cluster, the Day-0 install and the handover to Argo CD, the add-ons, the public shop on `my-azure-shop.co`, and the switch to managed Redis, PostgreSQL and Event Hubs with Entra-only authentication. The **whole Azure environment was destroyed the same night to stop costs**. Only the Terraform state backend in North Europe (`rg-tfstate-neu`) is kept. The domain no longer serves the shop.
>
> The code is complete and redeployable. **To bring it back**, follow the runbook in [`terraform/environments/platform/README.md`](../../terraform/environments/platform/README.md), then read [Bringing it back](#bringing-it-back) below for the per-cluster facts that change on a new deployment.

**How claims are marked on this page:**

| Word | Meaning |
|---|---|
| **Verified** | Observed on the running cluster or in Azure on 2026-12-04 (command output was captured; the raw evidence is kept locally, not published) |
| **Implemented** | In the code in this repository; the behaviour wasn't separately captured |
| **Unverified** | An inference or a documented behaviour that wasn't tested here, with what would close it |
| **Not found** | Not in the code, the docs or the recorded evidence |

No performance claims are made. Nothing was benchmarked.

## Contents

1. [The platform in one picture](#1-the-platform-in-one-picture)
2. [Repository map](#2-repository-map)
3. [Conventions](#3-conventions)
4. [Terraform design](#4-terraform-design)
5. [Day 0 and the handover to Argo CD](#5-day-0-and-the-handover-to-argo-cd)
6. [Who owns what after the handover](#6-who-owns-what-after-the-handover)
7. [Cilium](#7-cilium)
8. [Ingress: Gateway, certificates and DNS](#8-ingress-gateway-certificates-and-dns)
9. [Egress and private connectivity](#9-egress-and-private-connectivity)
10. [Identities end to end](#10-identities-end-to-end)
11. [The workload deployment pattern](#11-the-workload-deployment-pattern)
12. [GitHub Actions](#12-github-actions)
13. [How it came together on 2026-12-04](#13-how-it-came-together-on-2026-12-04)
14. [Lessons and open items](#14-lessons-and-open-items)
15. [Cost, destroy and redeploy](#15-cost-destroy-and-redeploy)

---

## 1. The platform in one picture

**The story.** Phase 1 was a disposable sandbox: a private AKS cluster created with **Bring Your Own CNI** (no network plugin at all), on which upstream Cilium was installed and studied in eight stages, up to replacing kube-proxy with eBPF ([Cilium lab summary](../cilium/README.md)). Phase 2 builds a long-lived platform on **the same foundation**: the same Terraform state backend and conventions, upstream Cilium on BYOCNI again (now 1.20.5, with WireGuard and Gateway API), the same kube-proxy patch, and the lessons from the sandbox. The sandbox was about depth; the platform is about breadth: GitOps, identity, ingress, managed data services and a real polyglot workload.

```mermaid
flowchart LR
    user["Visitor (browser)"]
    dns["Azure DNS zone<br/>my-azure-shop.co"]
    op["Operator workstation<br/>az, kubectl, terraform"]
    gh["GitHub Actions<br/>OIDC, no secret"]

    subgraph azure["Azure, Sweden Central"]
        bastion["Azure Bastion Standard<br/>native-client tunnel"]
        acr["ACR Basic<br/>crplatformsdc"]
        subgraph vnet["vnet-platform-sdc 10.50.0.0/16"]
            api["AKS API server<br/>private endpoint only"]
            lb["AKS Standard Load Balancer<br/>public IP for the Gateway"]
            subgraph aks["AKS nodes: BYOCNI + upstream Cilium 1.20.5"]
                envoy["Cilium Gateway<br/>per-node cilium-envoy<br/>TLS terminates here"]
                fp["frontend-proxy (Envoy)"]
                svcs["Shop services<br/>cart, checkout, product-catalog,<br/>accounting, ..."]
                argo["Argo CD"]
                aso["Azure Service Operator"]
            end
            pe["Private endpoints<br/>Managed Redis, Event Hubs"]
            pg["PostgreSQL Flexible Server<br/>VNet-integrated"]
        end
        entra["Microsoft Entra ID"]
    end

    user -->|"1. resolve"| dns
    user -->|"2. HTTPS 443"| lb
    lb --> envoy
    envoy -->|"HTTPRoute"| fp
    fp --> svcs
    svcs -->|"Entra token, TLS"| pe
    svcs -->|"Entra token, TLS"| pg
    svcs -.->|"Workload ID token exchange"| entra
    op -->|"az network bastion tunnel"| bastion
    bastion -->|"TCP 443"| api
    gh -->|"AcrPush via OIDC"| acr
    acr -->|"kubelet AcrPull"| aks
    argo -->|"reads Git main"| gh
    aso -->|"identities, role assignments"| entra
```

- **Private API.** The API server has no public FQDN. The only way in is Azure Bastion with native-client tunnelling and Entra ID + Azure RBAC ([ADR 0003](../decisions/0003-azure-bastion-native-client-access.md)).
- **Public ingress** is one shared Cilium Gateway behind the AKS load balancer, with a Let's Encrypt wildcard certificate and DNS records managed from Git ([ADR 0004](../decisions/0004-cilium-gateway-api-not-agc.md)).
- **Data** lives in managed Azure services reached privately, with Entra tokens instead of passwords.
- **Delivery.** Terraform creates Azure and installs Cilium and Argo CD once; Argo CD then manages everything in the cluster from Git, including itself ([ADR 0005](../decisions/0005-terraform-bootstrap-argocd-self-management.md)).

## 2. Repository map

Only the platform's parts are listed. The Phase 1 sandbox lives in `terraform/environments/cilium-sandbox/` and `docs/cilium/`.

| Path | What lives there | Why it's separate |
|---|---|---|
| [`terraform/bootstrap/state-storage/`](../../terraform/bootstrap/state-storage/) | The remote-state backend: an Entra-only storage account in North Europe (shared keys off, versioning, 30-day soft delete, `prevent_destroy`, a `CanNotDelete` lock) | Created once, before everything else; never recreated or moved. Shared by both phases with different state keys |
| [`terraform/environments/platform/infra/`](../../terraform/environments/platform/infra/) | Every Azure resource of the platform: network, AKS, Bastion, ACR, DNS zone, managed data services, the ASO controller identity | Talks only to ARM, so it can be planned from anywhere with Azure access |
| [`terraform/environments/platform/bootstrap/`](../../terraform/environments/platform/bootstrap/) | The Day-0 install. Today it holds only [`removed.tf`](../../terraform/environments/platform/bootstrap/removed.tf); the install itself is kept at git tag `platform-day0` | Needs the private API (through Bastion) and must end with an empty state ([§5](#5-day-0-and-the-handover-to-argo-cd)) |
| [`terraform/modules/aks-byocni/`](../../terraform/modules/aks-byocni/) | Private BYOCNI AKS, its control-plane identity, and the AzAPI preview patch that disables kube-proxy | Reused shape from Phase 1, with every setting commented |
| [`terraform/modules/bastion/`](../../terraform/modules/bastion/) | Bastion Standard, its NSG with Microsoft's documented rule set, the public IP | Toggled with `enable_bastion`: it bills hourly and can't be stopped |
| [`argocd/apps/`](../../argocd/apps/) | One Argo CD `Application` per component, plus [`root.yaml`](../../argocd/apps/root.yaml) (app of apps) | The root watches this directory; adding a file adds a component |
| [`argocd/values/<component>/`](../../argocd/values/) | Our Helm values for each upstream chart: `values.yaml` (design) and `values-env.yaml` (per-cluster facts) | The same files are read by Terraform on Day 0 and by Argo CD afterwards |
| [`argocd/manifests/`](../../argocd/manifests/) | Plain manifests: the shared Gateway, ClusterIssuers, the certificate, the shop's namespace and HTTPRoutes, ExternalDNS's Azure config | Things no upstream chart provides |
| [`argocd/charts/azure-workload-identity/`](../../argocd/charts/azure-workload-identity/) | A small in-repo chart: one Entra workload identity = one values file, rendered as ASO resources | Identities are repeated per component; the chart makes each one a reviewed values file ([§10](#10-identities-end-to-end)) |
| [`.github/workflows/astronomy-shop.yml`](../../.github/workflows/astronomy-shop.yml) | Test, build and push the modified shop services to ACR with GitHub OIDC | CI builds images; it never changes deployment configuration ([§12](#12-github-actions)) |
| [`app/postgres/astronomy-db-entra.sql`](../../app/postgres/astronomy-db-entra.sql) | The one-time PostgreSQL setup: Entra roles for two workload identities, schema, product data | Database roles for Entra principals are SQL, with no ARM or ASO equivalent |
| `app/astronomy-shop/` | The upstream OpenTelemetry Demo 3.1.0 source, imported with `git subtree --squash` | Upstream code; our changes are opt-in Entra auth in four services ([§11](#11-the-workload-deployment-pattern)) |
| [`docs/decisions/`](../decisions/README.md) | ADRs 0001–0006 | The decisions behind this design |
| [`.gitleaks.toml`](../../.gitleaks.toml) | Gitleaks rules: defaults plus a narrow allowlist for upstream demo values | See [§3](#3-conventions) |

<details>
<summary><b>Tree view</b></summary>

```text
.github/workflows/astronomy-shop.yml     CI for the four modified services
.gitleaks.toml                           secret scanning, narrow upstream allowlist
app/
  astronomy-shop/                        upstream 3.1.0 (git subtree --squash)
  postgres/astronomy-db-entra.sql        Entra-only database setup
argocd/
  apps/                                  root.yaml + one Application per component
  charts/azure-workload-identity/        in-repo chart: ASO identity resources
  manifests/{gateway,astronomy-shop,external-dns}/
  values/
    cilium/           values.yaml, values-env.yaml (k8sServiceHost)
    argocd/           values.yaml
    aso/              values.yaml, values-env.yaml (controller client/tenant/subscription IDs)
    cert-manager/     values.yaml
    external-dns/     values.yaml
    platform-identities/   values-env.yaml + one file per platform identity
    astronomy-shop/   values.yaml, values-service-release.yaml,
                      services/<svc>.yaml, identities/<svc>.yaml
terraform/
  bootstrap/state-storage/               remote state (North Europe)
  modules/{aks-byocni,bastion}/
  environments/platform/
    infra/                               Azure resources
    bootstrap/                           removed.tf only (Day 0 at tag platform-day0)
```

</details>

## 3. Conventions

### Naming

| Pattern | Examples | Source |
|---|---|---|
| `<type>-<name>-<region code>` with `name = platform` and `swedencentral → sdc` | `rg-platform-sdc`, `vnet-platform-sdc`, `aks-platform-sdc`, `bas-platform-sdc` | `local.suffix` in [`network.tf`](../../terraform/environments/platform/infra/network.tf) |
| Groups around the main one | `rg-platform-sdc-nodes` (AKS-managed), `rg-platform-sdc-identities` (where ASO creates identities) | `aks-byocni`, `identity-aso.tf` |
| Globally unique data-service names get a 6-character token from `md5(<resource group ID>)` | `amr-platform-sdc-<token>`, `psql-platform-sdc-<token>`, `evhns-platform-sdc-<token>` | [`data-network.tf`](../../terraform/environments/platform/infra/data-network.tf) |
| Registry: alphanumeric only | `crplatformsdc` | `acr_name` |
| Bootstrap identities | `id-aks-cp-platform-sdc` (control plane), `id-aso-controller-platform-sdc` | Terraform |
| Workload identities | Azure name `id-<name>` (for example `id-cart`), Kubernetes resources named `<name>`, ConfigMap `<name>-identity` | [`_helpers.tpl`](../../argocd/charts/azure-workload-identity/templates/_helpers.tpl) |
| PostgreSQL roles | the identity's Azure name: `id-accounting`, `id-product-catalog` | [`astronomy-db-entra.sql`](../../app/postgres/astronomy-db-entra.sql) |
| Argo CD | `astronomy-shop-<service>` for per-service releases, `identity-<name>` for identity releases | [`argocd/apps/`](../../argocd/apps/) |

Every Terraform resource carries the tags `project`, `component`, `lifecycle` and `managed-by = terraform`.

### `values.yaml` vs `values-env.yaml`

- `values.yaml` is the **design**: every value that matters, set explicitly even where it equals the chart default, with a comment saying why.
- `values-env.yaml` holds **per-cluster, non-secret facts** a chart needs and that only exist after Terraform runs: Cilium's `k8sServiceHost` (the private API FQDN), ASO's controller client ID, tenant and subscription, and the shared identity facts (subscription, identities resource group, cluster name).
- They're **committed to Git on purpose** (owner decision, 2026-11-29). Terraform outputs are never piped into Argo CD (no "GitOps Bridge"); the operator records them by hand after `terraform apply`. Argo CD reads GitHub `main`, so a new fact must be pushed before Argo CD needs it.
- Honest caveat: a few other files also carry per-cluster facts, because their format can't reference a values file: the subscription ID in role-assignment scopes, the ClusterIssuers and ExternalDNS's `azure.json`, and the data-service hostnames in the shop's service values. A redeploy must check them too ([§15](#bringing-it-back)).

### Argo CD

- **Manual sync everywhere.** No Application has automated sync. Every change is a commit, a `argocd app diff`, then a manual sync. Pruning stays off unless chosen in a sync.
- **Sync waves** order the root's Applications: `gateway-api-crds` (-10) → `cilium` (-3) → `argocd` (-2) → `cert-manager` (0) → `aso`, `external-dns` (1) → `platform-identities` (2) → `gateway` (3) → `astronomy-shop-identities` (9) → `astronomy-shop` (10) → the per-service releases (11). Inside the identity chart, the namespace is wave -1, the identity and cluster mirror wave 0, the federated credential and role assignments wave 1. With manual sync, the waves mainly document the dependency order; each child was synced by hand in that order.
- **Platform Applications can't take the platform down with them.** None has the `resources-finalizer`, and `cilium`, `argocd`, `root`, `gateway-api-crds`, `cert-manager`, `aso`, `external-dns`, `gateway` and `platform-identities` use `Delete=false`. Deleting one of those Application objects removes reconciliation, never the workload (tested with `cilium`, [§5](#5-day-0-and-the-handover-to-argo-cd)). The shop's Applications don't set `Delete=false`; fraud-detection was removed with `argocd app delete --cascade`.
- **`ServerSideApply=true`** where objects are too big for client-side apply's 262,144-byte annotation: `argocd` (its `applicationsets` CRD is about 425 KB), `gateway-api-crds`, `cert-manager` and `aso`. The Gateway API CRDs also use `Prune=false`.
- **Upstream charts are consumed directly**, never vendored: multi-source Applications combine the chart repository with `$values` from this repository.
- **Tracking:** `application.resourceTrackingMethod: annotation` (the Argo CD 3.x default, set explicitly).
- **One cluster-wide `ignoreDifferences`** for the two `namespaceSelector` entries the AKS admissions enforcer appends to every admission webhook ([§5](#what-went-differently)). Applications that own webhooks (`cert-manager`, `aso`) also set `RespectIgnoreDifferences=true`.
- All Applications use the `default` AppProject. Dedicated AppProjects: **not found** (not created yet).

### Pinned versions

| Component | Version | Where |
|---|---|---|
| Terraform / azurerm / azapi | `~> 1.15` / `~> 5.15` / `~> 2.14` | `versions.tf`, lock files committed |
| helm provider / alekc/kubectl | `~> 3.3` / `~> 3.0` | bootstrap `versions.tf` |
| AKS | Kubernetes 1.36.5 (Cilium 1.20 tests 1.33–1.36; 1.37 not used) | `terraform.tfvars.example` |
| Cilium | chart and image 1.20.5 | `argocd/apps/cilium.yaml` |
| Argo CD | chart `argo-cd` 10.20.0 (Argo CD v3.6.3) | `argocd/apps/argocd.yaml` |
| Gateway API CRDs | v1.6.3, standard channel (the version Cilium 1.20.5's docs pin) | `argocd/apps/gateway-api-crds.yaml` |
| cert-manager | v1.21.3 | `argocd/apps/cert-manager.yaml` |
| Azure Service Operator | 2.22.0 | `argocd/apps/aso.yaml` |
| ExternalDNS | chart 1.24.0 (v0.24.0) | `argocd/apps/external-dns.yaml` |
| Astronomy Shop | chart `opentelemetry-demo` 0.42.8 (app 3.1.0) | `argocd/apps/astronomy-shop*.yaml` |
| PostgreSQL | 17 | `postgres_version` |
| GitHub Actions | every action pinned to a commit SHA, with the tag in a comment | the workflow |
| Modified shop images | tagged with the Git commit SHA of the CI run that built them | `argocd/values/astronomy-shop/services/` |

### Terraform

- **Saved-plan apply:** `terraform plan -out=tfplan`, read the plan (not only its summary line), `terraform apply tfplan`. Saved plans are git-ignored.
- **Verify on the real system**, not from apply output or ARM readback ([§4](#the-azapi-kube-proxy-patch)).
- **`enable_*` toggles** for everything that costs money on its own: `enable_bastion`, `enable_redis`, `enable_postgres`, `enable_eventhubs` (all default `false`). ASO's permissions on a data service only exist while the service is enabled.
- **`resource_provider_registrations = "none"`:** Terraform never registers resource providers as a side effect; the operator does it explicitly.
- `azapi` only for azurerm gaps, after checking that the property exists in the chosen API version.

### Git and secrets

- Conventional Commits (`type(scope): subject` plus a body explaining why), explicit `git add <paths>`, commits ordered so none links to a file that doesn't exist yet.
- `gitleaks git --pre-commit --staged` before every commit, a full-history scan before every push.
- **`.gitleaks.toml`:** the default rules plus three narrow allowlists, all limited to rule `generic-api-key`. The imported upstream tree contains public demo and test values (Phoenix `secret_key_base` in local-compose and test configs, Grafana's well-known default `secret_key`, PostHog client keys in test fixtures). Upstream files stay unmodified so `git subtree pull` stays clean, so those exact files are allowlisted, plus the parentless squash commit of the import, plus a regex for `valkey:<version>` image references (the "key" inside "valkey" matches the rule).
- **Git-ignored:** Terraform state, `*.tfvars` (only `*.tfvars.example` is committed), saved plans, kubeconfigs, `.env` files, keys and certificates, and the local learning notes and raw evidence (`docs/platform/*.md` except this README, `docs/platform/evidence/`, and the equivalents under `docs/cilium/` and `docs/architecture/`). See [`.gitignore`](../../.gitignore).

## 4. Terraform design

### Two roots, and why

```mermaid
flowchart TB
    state[("State backend<br/>sttfstateneu001lab, North Europe<br/>Entra-only")]
    subgraph infra["Root: platform/infra<br/>key environments/platform-infra.tfstate"]
        net["network.tf"]
        aksm["module aks-byocni"]
        basm["module bastion (count)"]
        misc["acr.tf, dns.tf"]
        data["data-*.tf (toggles)"]
        idaso["identity-aso.tf"]
    end
    subgraph boot["Root: platform/bootstrap<br/>key environments/platform-bootstrap.tfstate"]
        day0["Day 0 (tag platform-day0):<br/>helm_release cilium, argocd<br/>kubectl_manifest root"]
        rem["Now: removed blocks only<br/>state empty"]
    end
    infra --> state
    boot --> state
    day0 -->|"handover"| rem
    infra -.->|"operator records facts by hand<br/>(values-env.yaml)"| boot
```

[ADR 0005](../decisions/0005-terraform-bootstrap-argocd-self-management.md) gives three reasons for the split:

1. **No providers configured from values that don't exist yet.** Configuring the Kubernetes and Helm providers from a cluster created in the same apply breaks plan, destroy and recreation. The bootstrap root's providers read a kubeconfig file instead (`~/.kube/platform.kubeconfig`).
2. **The private API is only reachable through Bastion.** Only the Azure-only root can be planned from places without the tunnel, such as CI.
3. **The Day-0 install gets its own small state, which ends empty** after the handover.

### What `infra/` creates

| File | Resources | Notes |
|---|---|---|
| [`network.tf`](../../terraform/environments/platform/infra/network.tf) | Resource group, VNet, `snet-aks-nodes`, `AzureBastionSubnet` | The root owns the address plan; modules receive subnet IDs. No subnet NSG on the nodes: VXLAN (UDP 8472) and WireGuard (UDP 51871) rely on the default intra-VNet rules |
| [`aks.tf`](../../terraform/environments/platform/infra/aks.tf) → [`aks-byocni`](../../terraform/modules/aks-byocni/main.tf) | Control-plane UAMI with **Network Contributor on the node subnet only**; the cluster; the kube-proxy patch; the operator's *AKS Cluster User Role* and *AKS RBAC Cluster Admin* on the cluster | See below |
| [`bastion.tf`](../../terraform/environments/platform/infra/bastion.tf) → [`bastion`](../../terraform/modules/bastion/main.tf) | NSG with the 8 documented rules, Standard public IP, Bastion Standard (`tunneling_enabled`, `ip_connect_enabled`; file copy and shareable links off) | `count = var.enable_bastion ? 1 : 0`. The subnet stays when Bastion is removed |
| [`acr.tf`](../../terraform/environments/platform/infra/acr.tf) | ACR Basic: no admin user, no anonymous pull; the kubelet identity gets *AcrPull* | Basic has no private endpoints, so it's reached over its public endpoint with Entra auth |
| [`dns.tf`](../../terraform/environments/platform/infra/dns.tf) | Public zone `my-azure-shop.co` | Delegated at the registrar to the zone's four name servers (`dns_name_servers` output) |
| [`data-network.tf`](../../terraform/environments/platform/infra/data-network.tf) | `snet-postgres` (/28, delegated), `snet-private-endpoints` (/27), private DNS zones linked to the VNet | Only created when a data service is enabled |
| [`data-redis.tf`](../../terraform/environments/platform/infra/data-redis.tf), [`data-postgres.tf`](../../terraform/environments/platform/infra/data-postgres.tf), [`data-eventhubs.tf`](../../terraform/environments/platform/infra/data-eventhubs.tf) | The managed data services | See below |
| [`identity-aso.tf`](../../terraform/environments/platform/infra/identity-aso.tf) | ASO's own identity and its constrained permissions | See below |
| [`outputs.tf`](../../terraform/environments/platform/infra/outputs.tf) | Operator conveniences: private FQDN, OIDC issuer, Bastion tunnel command, ACR login server, DNS name servers, ASO client ID, identities RG, Redis hostname and database ID, PostgreSQL FQDN, Kafka bootstrap server | Never piped into Argo CD |

**Key AKS settings** (all commented in the module): `network_plugin = "none"` with `pod_cidr = 10.244.0.0/16`; private API with `private_cluster_public_fqdn_enabled = false` and `run_command_enabled = false`; `local_account_disabled` with Entra ID + Azure RBAC; `oidc_issuer_enabled` and `workload_identity_enabled`; 2 × `Standard_D4as_v7` with `max_pods = 60` and a 64 GB managed OS disk ([ADR 0006](../decisions/0006-node-sizing-and-quota.md)); `node_os_upgrade_channel = "None"` (a surge node doesn't fit the 10-vCPU quota); only the Azure Disk CSI driver; `sku_tier = "Free"`; `outbound_type = "loadBalancer"`.

### The AzAPI kube-proxy patch

azurerm 5.15 has no kube-proxy setting, so `azapi_update_resource.disable_kube_proxy` sets `properties.networkProfile.kubeProxyConfig.enabled = false` on the cluster. **The API version must be a `-preview` one** (`2026-09-02-preview`; a variable validation rejects anything else): the property exists only in preview schemas, and in Phase 1 a stable version accepted the request, reported success and silently dropped it. It needs the `KubeProxyConfigurationPreview` feature registered.

**Verified:** the patch took 9m37s (a full managed-cluster update). ARM read the property back as `{}`, exactly as in Phase 1, so the readback proves nothing. On the cluster, `kubectl -n kube-system get ds kube-proxy` returned `NotFound`, and after Cilium was installed both nodes had no `KUBE-SERVICES` or `KUBE-SVC-*` chains, so no iptables flush was needed (unlike Phase 1).

### Address plan

| Range | Use |
|---|---|
| `10.50.0.0/16` | VNet (distinct from the sandbox's `10.40.0.0/16`) |
| `10.50.0.0/24` | AKS nodes and the API server's private endpoint |
| `10.50.1.0/26` | `AzureBastionSubnet` (name and minimum size fixed by Azure) |
| `10.50.2.0/28` | `snet-postgres`, delegated to `Microsoft.DBforPostgreSQL/flexibleServers` |
| `10.50.3.0/27` | `snet-private-endpoints` (Managed Redis, Event Hubs) |
| `10.244.0.0/16` | Pods: AKS `pod_cidr` = Cilium cluster-pool, one `/24` per node |
| `10.100.0.0/16`, `10.100.0.10` | Services, CoreDNS |

Private DNS zones, each linked to the VNet without auto-registration: `privatelink.redis.azure.net`, `privatelink.servicebus.windows.net`, and `platform-sdc.private.postgres.database.azure.com` (Flexible Server's private-access zone). The API server's zone (`privatelink.swedencentral.azmk8s.io`) is created and linked by AKS (`private_dns_zone_id = "System"`).

### Bastion

Bastion Standard is the cheapest SKU with native-client tunnelling and IP connect. The NSG implements Microsoft's documented rule set. **Correction kept visible:** the first version of the module allowed only 443 outbound to the VNet; the plan review caught that Microsoft's required set includes `AllowSshRdpOutbound` (22, 3389), and the owner restored it, with 443 added for the AKS API tunnel. Inbound 443 is open to the internet by design; access is controlled by Entra sign-in and Azure RBAC, not a source-IP list.

### The ASO controller identity (`identity-aso.tf`)

ASO can't create the identity it authenticates with, so this one identity is a **Terraform-owned bootstrap exception**:

- A UAMI `id-aso-controller-platform-sdc` with a federated credential for `system:serviceaccount:azureserviceoperator-system:azureserviceoperator-default`.
- **Managed Identity Contributor** on `rg-platform-sdc-identities` only: ASO creates workload identities and their federated credentials there and nowhere else.
- **Reader** on `rg-platform-sdc`: for the read-only ManagedCluster mirror ([§10](#10-identities-end-to-end)).
- **Role Based Access Control Administrator with ABAC conditions, one assignment per scope.** The condition allows writing or deleting role assignments **only for the listed role definitions and only for principals of type `ServicePrincipal`**:

| Scope | Roles ASO may assign there |
|---|---|
| `rg-platform-sdc` | Reader |
| DNS zone `my-azure-shop.co` | DNS Zone Contributor |
| Registry `crplatformsdc` | AcrPush |
| Event Hubs namespace (when enabled) | Azure Event Hubs Data Sender, Azure Event Hubs Data Receiver |

- **A custom role for Managed Redis access policies.** Redis data access is an access-policy assignment, not an Azure RBAC role, so the delegation above can't cover it. The custom role has exactly five actions (read the cache, read databases, read/write/delete `accessPolicyAssignments`) and is assigned on the cache only. The built-in *Azure Managed Redis Contributor* would also allow managing the cache itself.

ASO gets no Owner or Contributor anywhere. **Verified:** Azure showed the three conditional RBAC Administrator assignments with their conditions, plus Reader and Managed Identity Contributor. **Unverified:** the conditions haven't been exercised negatively (test: an ASO `RoleAssignment` for, say, Contributor on the zone must fail with an authorization error).

### Managed data services

All three are behind toggles, private, and **Entra-only**:

| Service | Settings | Network |
|---|---|---|
| **Azure Managed Redis** (cart) | `Balanced_B0`, no HA, `EnterpriseCluster` clustering, TLS on port 10000, **access keys disabled** | Public access disabled; private endpoint (`redisEnterprise`) |
| **PostgreSQL Flexible Server** (product-catalog, accounting) | v17, **password auth disabled**, Entra admin = the operator, database `astronomy_db`, `azure.extensions = PG_STAT_STATEMENTS` (the schema script creates it), 32 GB storage, 7-day backups | VNet-integrated in the delegated subnet, no public endpoint |
| **Event Hubs Standard** (checkout, accounting) | 1 TU, **local/SAS auth disabled**, TLS 1.2, hub `orders` (2 partitions), consumer group `accounting` | Public access disabled; private endpoint (`namespace`); Kafka endpoint on 9093 |

**The PostgreSQL SKU story.** The intended SKU was `B_Standard_B1ms` (about $0.02/h). On 2026-12-04 Sweden Central refused every burstable size with `RegionalAllocationFailed` ("We do not have sufficient capacity for the requested compute size in this region"): B1ms with no zone, in zones 1, 2 and 3, and B2s. `az vm list-skus`-style listings still advertised them. The owner chose the smallest General Purpose size, **`GP_Standard_D2ds_v5`** (about $0.19/h), now the variable default with the reason in a comment, plus a `postgres_zone` variable and `ignore_changes = [zone]`. Scaling down to B1ms in place (with a restart) is an open item.

Two things Terraform deliberately doesn't do: it doesn't create the Redis access-policy assignment (azurerm has the resource, but ASO owns access policies), and it can't create PostgreSQL roles for Entra principals (that's SQL; [§6](#6-who-owns-what-after-the-handover)).

## 5. Day 0 and the handover to Argo CD

### Day 0

Nothing schedules on a BYOCNI cluster before a CNI exists, and Argo CD can't install itself. The Day-0 configuration (kept at tag `platform-day0`) does three things, in order:

1. `helm_release.cilium`: chart `cilium` 1.20.5 into `kube-system` with `argocd/values/cilium/values.yaml` then `values-env.yaml`. A **precondition** refuses to run while `k8sServiceHost` isn't an `*.azmk8s.io` FQDN.
2. `helm_release.argocd`: chart `argo-cd` 10.20.0 into `argocd` with `argocd/values/argocd/values.yaml`.
3. `kubectl_manifest.root` (community provider `alekc/kubectl`): applies [`argocd/apps/root.yaml`](../../argocd/apps/root.yaml), the same file the root later manages from Git. Rejected alternatives: `kubernetes_manifest` needs the Application CRD at plan time and fails on a fresh cluster; the `argocd-apps` chart would need a second copy of the root written as Helm values and one more release to give up.

**Parity rule:** chart repository, version, release name, namespace and values files are exactly the ones the Argo CD Applications declare, in the same order, with no `set` blocks. Terraform reads the local files; Argo CD reads GitHub `main`. So the per-cluster facts and the tag are pushed **before** the bootstrap apply, because the root starts fetching from GitHub the moment it exists.

### The handover

```mermaid
sequenceDiagram
    autonumber
    participant TF as Terraform (bootstrap root)
    participant K as Cluster
    participant A as Argo CD
    participant G as Git (main)
    TF->>K: helm install cilium, argocd (Helm v3 SDK)
    TF->>K: apply root Application
    A->>G: fetch argocd/apps and $values
    Note over A,K: argocd app diff root, then manual sync:<br/>creates Applications cilium and argocd
    A->>G: render the same charts (helm template, Helm v4)
    Note over A,K: diff against live objects:<br/>only tracking annotations, plus one real difference
    A->>K: manual sync, prune off: apply render,<br/>stamp tracking annotation
    Note over K: drift test: scale cilium-operator,<br/>Argo CD shows OutOfSync, sync reverts it
    TF->>TF: removed blocks with destroy = false<br/>plan: 0 to destroy, state list empty
    Note over K: deletion test: delete Application cilium,<br/>CNI untouched, root re-creates it
```

Five separate things are involved, and only some change hands:

| # | Thing | After the handover |
|---|---|---|
| 1 | Terraform state (`helm_release.cilium`, `helm_release.argocd`, `kubectl_manifest.root`) | **Gone**: `removed` blocks forget them without calling the provider's delete |
| 2 | Helm's release record (`sh.helm.release.v1.<name>.v1` Secrets) | **Left behind**, inert for Argo CD. A manual `helm upgrade` would now fight Argo CD. Deleting them is a separate, reviewed step (not done) |
| 3 | The Kubernetes objects the charts rendered | Unchanged, now reconciled by Argo CD |
| 4 | Argo CD's `argocd.argoproj.io/tracking-id` annotation | **Added** by the first sync |
| 5 | The Application objects | Managed by the root, which manages itself |

Adoption is "apply my render and stamp my annotation". Argo CD renders with `helm template`; it never runs `helm install` and never reads Helm's release record.

**Verified results:** Argo CD's own 38 objects differed only by the tracking annotation, and the sync (server-side apply) restarted none of its pods. The root, `cilium` and `argocd` ended Synced/Healthy. The `removed` plan read "will no longer be managed by Terraform, but will not be destroyed", `Plan: 0 to add, 0 to change, 0 to destroy`, and `terraform state list` was empty afterwards. Deleting the `cilium` Application (no finalizers) left both Cilium DaemonSets, the operator and Hubble untouched and cross-node traffic working; a root sync re-created it, and it re-adopted the same objects with zero restarts.

### What went differently

- **The Helm engine is part of parity.** Cilium's diff had 30 objects; 29 differed only by the annotation. One was real: the live agent DaemonSet had an empty `--k8s-api-server-urls=` flag that Argo CD's render lacked. The chart default `k8s.apiServerURLs: ~` is null, and the template emits the flag when `hasKey` is true. The Terraform helm provider 3.3.0 uses the Helm v3.20.2 SDK and keeps the null key; Argo CD 3.6.3's repo-server runs Helm v4.3.2 and drops it. Syncing removed the empty flag, which rolled the Cilium DaemonSet once; with `maxUnavailable: 2`, both agents restarted together. That was accepted as one controlled restart. **Correction kept visible:** the local render check done the day before used Helm v4 too, so it couldn't have shown this. Compare with `helm get manifest` (what was actually installed), not only a local `helm template`.
- **The root Application's own diff.** The stored Application drops the default `directory.recurse: false`, which would have been a permanent diff, so the redundant line was removed from Git.
- **The AKS admissions enforcer** (later, with cert-manager) appends `control-plane NotIn ["true"]` and `kubernetes.azure.com/managedby NotIn ["aks"]` to every admission webhook's `namespaceSelector`. In GitOps that's a permanent diff unless ignored, so [`argocd/values/argocd/values.yaml`](../../argocd/values/argocd/values.yaml) ignores exactly those two entries with jq paths, cluster-wide.
- **Auto-repair overlapped the bootstrap.** The kube-proxy patch made the nodes join about 10 minutes before Cilium arrived. AKS auto-repair escalated restart → reimage → redeploy on both nodes while they were NotReady, and the redeploys ran to completion after Cilium had made the nodes Ready, briefly disrupting the freshly installed pods. Everything recovered without help.

### Recovery

- **Argo CD broken:** render `argo/argo-cd` 10.20.0 with `argocd/values/argocd/values.yaml` from the same Git revision and apply it through the tunnel (break-glass).
- **Cluster lost:** check out the Day-0 bootstrap root from tag `platform-day0`, apply it against the new cluster with an empty state, then repeat the handover. **Correction kept visible:** an earlier version of ADR 0005 said the emptied root could be re-applied; it can't, because it holds only `removed` blocks.

## 6. Who owns what after the handover

| Owner | Owns | Changed how |
|---|---|---|
| **Terraform `platform/infra`** | Resource groups, VNet and subnets, private DNS zones, AKS, Bastion, ACR, the public DNS zone, Managed Redis, PostgreSQL (server, database, Entra admin, extension allowlist), Event Hubs (namespace, hub, consumer group, private endpoints), the ASO controller identity and its permissions, the custom Redis role, the kubelet's AcrPull, the operator's cluster roles | Saved plan, review, apply |
| **Terraform `platform/bootstrap`** | Nothing (state empty) | Only for recovery, from tag `platform-day0` |
| **Argo CD** | Everything in the cluster: Cilium, Argo CD itself, the root, the Gateway API CRDs, cert-manager, ASO, ExternalDNS, the Gateway and certificates, the identity resources (as Kubernetes objects), the shop | Commit, push, `argocd app diff`, manual sync |
| **ASO** | Workload identities in Azure: UAMIs, federated credentials, role assignments, the Redis access-policy assignment. The ManagedCluster is only mirrored read-only (`reconcile-policy: skip`) | Reconciles the custom resources Argo CD applies |
| **AKS** | The node resource group (VM scale set, load balancer and its rules, egress IP, the API private DNS zone, kubelet identity), the Workload ID webhook, its own add-on Helm releases (`aks-managed-workload-identity`, `aks-managed-overlay-upgrade-data`), auto-repair | Not touched; never adopted by Argo CD |
| **Cilium operator** | The Gateway's `LoadBalancer` Service and its generated Envoy configuration | Derived from the Gateway and HTTPRoutes in Git |
| **cert-manager / ExternalDNS** | The certificate Secret and ACME TXT records / the A and TXT records for routes in the public zone | Derived from manifests in Git |
| **The operator, by hand** | Registrar NS delegation; resource-provider registration; recording per-cluster facts in `values-env.yaml`; the **one-time PostgreSQL SQL** ([`astronomy-db-entra.sql`](../../app/postgres/astronomy-db-entra.sql)) run as the server's Entra admin; GitHub repository variables; Bastion on/off; stopping the cluster | Documented runbook steps |

Terraform and ASO never manage the same Azure resource. ASO refers to Terraform-owned parents (the zone, the registry, the resource groups, the Redis database, the event hub) by ARM ID (`owner.armId`) and only mirrors the cluster.

## 7. Cilium

All settings are in [`argocd/values/cilium/values.yaml`](../../argocd/values/cilium/values.yaml), one file for both Terraform and Argo CD.

| Setting | Value | Why |
|---|---|---|
| `aksbyocni.enabled` | `true` | Required for AKS clusters created with `network_plugin = "none"` |
| IPAM | `cluster-pool`, `10.244.0.0/16`, `/24` per node | Must equal the AKS `pod_cidr`; the chart default `10.0.0.0/8` would overlap the VNet |
| Routing | `tunnel`, `vxlan` | The datapath Cilium documents for AKS BYOCNI; native routing isn't documented there ([ADR 0002](../decisions/0002-byocni-upstream-cilium.md)) |
| kube-proxy replacement | `"true"`, `k8sServiceHost` = private API FQDN, port 443 | Without kube-proxy the `kubernetes` ClusterIP can't bootstrap the component that implements it |
| Encryption | WireGuard, `nodeEncryption: false` | Transparent pod-to-pod encryption between nodes |
| L7 | `l7Proxy: true`, Envoy DaemonSet | L7 policy and Gateway API |
| Hubble | Relay and UI, ClusterIP; `tls.auto.method: cronJob` | The chart default `helm` regenerates certificates on every render, a permanent Argo CD diff |
| Rollouts | `rollOutCiliumPods`, `operator.rollOutPods`, `envoy.rollOutPods` | A values change in Git restarts the right pods by itself |
| Operator | 1 replica | Two nodes; saves memory |
| Gateway API | `gatewayAPI.enabled: true` | Enabled after the CRDs existed |

**Verified on both nodes:** `KubeProxyReplacement: True` with socket LB and full coverage; `Routing: Network: Tunnel [vxlan]`; `Masquerading: IPTables`; `Encryption: Wireguard [NodeEncryption: Disabled, cilium_wg0 …, Port: 51871, Peers: 1]`; cluster health 2/2.

### WireGuard: what is and isn't encrypted

Packet captures on a node, while a test pod curled pods on the same and the other node:

| Traffic | Encrypted? | Evidence |
|---|---|---|
| Pod → pod on another node | **Yes** | **Verified.** On `eth0` only UDP 51871 between node IPs, zero packets on VXLAN 8472. Inside `cilium_wg0` the packets are still VXLAN, and the VNI still carries the sender's security identity, exactly as in Phase 1 |
| Pod → pod on the same node | No, by design | **Verified.** Zero packets on `cilium_wg0`; the SYN goes veth to veth |
| Gateway Envoy → backend pod on another node | Yes, per Cilium's encryption matrix ("remote Pod via L7 Proxy or L7 Ingress Service") | **Unverified here**: not captured |
| Node → node host traffic | No (`nodeEncryption: false`; Beta upstream) | Configuration |
| Internet → load balancer → node | No (outside Cilium); the browser's TLS ends at the Gateway | Configuration |
| Pod → managed data services | Not WireGuard (the far end isn't a Cilium node); protected by each service's TLS: Redis TLS on 10000, PostgreSQL `sslmode=require`, Kafka SASL_SSL | Inferred from configuration |

It's node-keyed transport encryption, not workload mTLS or a service mesh. **Verified side findings:** the route MTU in pods is 1355 (device 1500, `cilium_wg0` 1405 = 1500 − 95 WireGuard overhead, minus 50 for VXLAN), giving TCP MSS 1315; the WireGuard public key changed across node reboots, was redistributed through the CiliumNode annotation without intervention, and survived an agent-only restart.

### Hubble

**Verified:** `hubble status` healthy with 2/2 nodes connected; flows show forwarding verdicts, overlay hops and policy verdicts. The Argo CD chart's own NetworkPolicies are enforced by Cilium, with zero drops in 2,000 sampled Argo CD flows. The API server's private endpoint resolves to the reserved `kube-apiserver` identity, so policies can target it with `toEntities: [kube-apiserver]`.

**Cilium's connectivity test:** 84 tests ran, **6 failed** (`no-policies`, `allow-all-except-world`, `hubble-workload`, `pod-to-itself-via-service`, `to-fqdns`, `check-log-errors`), 54 were skipped by version or feature conditions. No connection failed: every failed action was a Hubble flow assertion that timed out, or `check-log-errors` counting the restarts caused by auto-repair. **Unverified:** whether the flow assertions fail because socket LB rewrites the Service IP at `connect()` or because of timing and a full flow buffer. Test: re-run only those tests on a settled cluster.

### Cilium as its own Gateway API controller

No separate ingress controller is installed. Cilium implements the Gateway API ([ADR 0004](../decisions/0004-cilium-gateway-api-not-agc.md)):

```mermaid
flowchart LR
    subgraph git["Git (applied by Argo CD)"]
        gw["Gateway gateway/public<br/>class cilium"]
        rt["HTTPRoutes"]
    end
    op["cilium-operator<br/>Gateway API controller"]
    cec["Generated Envoy config<br/>(CiliumEnvoyConfig, per Cilium docs)"]
    svc["Service cilium-gateway-public<br/>type LoadBalancer, ETP Cluster"]
    ccm["AKS cloud provider"]
    lb["Azure Standard LB<br/>public frontend, rules 80/443,<br/>TCP probes on the NodePorts"]
    node["Any node: Cilium eBPF<br/>(KPR) service handling"]
    envoy["cilium-envoy on that node<br/>TLS termination, routing"]
    be["Backend pod, e.g. frontend-proxy:8080"]

    gw --> op
    rt --> op
    op --> cec
    op --> svc
    svc --> ccm --> lb
    lb --> node --> envoy --> be
```

- **GatewayClass `cilium`** is created by the Cilium chart when the Gateway API CRDs are present. **Verified:** `ACCEPTED True` ("The default Cilium GatewayClass"). The chart renders it only when `.Capabilities` shows the Gateway API, so a local `helm template` didn't render it while Argo CD (which passes the cluster's API versions) did. Enabling Gateway API also added a `ValidatingAdmissionPolicy gateway.cilium.io` and RBAC for Secrets in the `cilium-secrets` namespace.
- **The operator reconciles** each Gateway into a `Service` of type `LoadBalancer` named `cilium-gateway-<gateway>` (**verified:** `gateway/cilium-gateway-public`), and Gateway plus HTTPRoutes into Envoy configuration (a `CiliumEnvoyConfig`, according to the Cilium docs; **not captured in this repo's evidence**).
- **The data path:** the Azure load balancer delivers to a node; Cilium's eBPF service handling hands the traffic to the **node-local `cilium-envoy`** (a DaemonSet, one per node), which terminates TLS and routes to backend pods, across nodes through WireGuard. The exact eBPF-to-Envoy redirect (TPROXY, `bpf.tproxy=false` by default per ADR 0004) is documented by Cilium and **wasn't inspected here**.
- **How the Azure LB reaches it (verified).** The AKS cloud provider created rules `…-TCP-80` and `…-TCP-443` with the backend port equal to the frontend port, and **TCP health probes on the Service's NodePorts** (31916 and 31572 in that deployment), not kube-proxy's healthz port 10256. Cilium's kube-proxy replacement serves those NodePorts, so the plan's risk (needing `kubeProxyReplacementHealthzBindAddr`) didn't materialise for an `externalTrafficPolicy: Cluster` Service. That the rules use floating IP (packets arrive addressed to the public IP) is an **inference** from the matching ports; the flag wasn't captured.
- **TLS terminates at the Gateway.** Backends receive plain HTTP inside the cluster.
- **Why not Application Gateway for Containers:** AGC proxies directly to pod IPs and supports Azure CNI and Azure CNI Overlay only. With BYOCNI and VXLAN, pod IPs exist only inside Cilium's overlay, so AGC can't reach them ([ADR 0004](../decisions/0004-cilium-gateway-api-not-agc.md)). Cilium's implementation also costs one public IP and LB rules on the existing load balancer instead of AGC's hourly charges.

## 8. Ingress: Gateway, certificates and DNS

### The shared Gateway `gateway/public`

Defined in [`argocd/manifests/gateway/gateway.yaml`](../../argocd/manifests/gateway/gateway.yaml), owned by the platform (Application `gateway`), in its own `gateway` namespace:

| Listener | Port | Hostname | TLS | Routes allowed from |
|---|---|---|---|---|
| `http` | 80 | any | none | `Same` namespace only: just the `http-to-https` redirect |
| `https-apex` | 443 | `my-azure-shop.co` | Terminate, Secret `my-azure-shop-co-tls` | Namespaces labelled `gateway.my-azure-shop.co/public: "true"` |
| `https-subdomains` | 443 | `*.my-azure-shop.co` | Terminate, same Secret | Same label |

Publishing something is an explicit, reviewed decision: a workload namespace needs the label (the shop's [`namespace.yaml`](../../argocd/manifests/astronomy-shop/namespace.yaml) has it), and only then can its HTTPRoutes attach. [`http-redirect.yaml`](../../argocd/manifests/gateway/http-redirect.yaml) sends all plain HTTP to HTTPS with a 301 and has no hostnames, so ExternalDNS publishes nothing for it.

### cert-manager

- **ClusterIssuers** `letsencrypt-staging` and `letsencrypt-prod` ([`cluster-issuers.yaml`](../../argocd/manifests/gateway/cluster-issuers.yaml)) solve **ACME DNS-01** in the Azure DNS zone. DNS-01 doesn't depend on the Gateway being reachable, and it's the only way to get a wildcard. No `clientID` is set, so cert-manager uses ambient Workload ID; no e-mail address is set (optional for ACME, and kept out of a public repository).
- **One Certificate** ([`certificate.yaml`](../../argocd/manifests/gateway/certificate.yaml)) covers the apex and `*.my-azure-shop.co`, used by both HTTPS listeners.
- **Staging first, then production:** the chain was proven against staging, then the issuer was switched in Git. **Verified:** the staging order needed two DNS-01 challenges on the same `_acme-challenge` name (apex and wildcard) and took about 2.5 minutes; the production certificate (issuer *Let's Encrypt YR2*) was Ready about 3 minutes after the switch.
- cert-manager runs with `config.enableGatewayAPI: true`, the Workload ID pod label, and `AZURE_CLIENT_ID` from the ConfigMap ASO writes, marked **optional** to break a bootstrap cycle (ASO needs cert-manager for its webhook certificates before it can create cert-manager's identity). The controller was restarted once after the identity existed.

### ExternalDNS

[`argocd/values/external-dns/values.yaml`](../../argocd/values/external-dns/values.yaml): source `gateway-httproute` (the only ingress API here), `domainFilters: [my-azure-shop.co]`, **TXT registry** with owner `aks-platform-sdc` and prefix `externaldns-`, and `policy: sync` (it started as `upsert-only` and was switched after the first end-to-end test). Its Azure config ([`azure-config.yaml`](../../argocd/manifests/external-dns/azure-config.yaml)) is a ConfigMap with `useWorkloadIdentityExtension: true` and no secret.

**Verified end to end** with a temporary test route before the shop existed: 2 seconds after the route was created, ExternalDNS wrote the A record and its TXT ownership record; `https://` returned 200 and `http://` a 301. Deleting the route made ExternalDNS delete both records about 20 seconds later.

### The shop's routes

[`httproute-shop.yaml`](../../argocd/manifests/astronomy-shop/httproute-shop.yaml) attaches to `https-apex` for `my-azure-shop.co`:

| Path | Action | Why |
|---|---|---|
| `/` | → `frontend-proxy:8080` | The storefront |
| `/images/`, `/flagservice/`, `/otlp-http/` | → `frontend-proxy` (through the `/` rule) | Product images, OFREP flag evaluation from browser code, browser spans to the collector |
| `/feature`, `/loadgen`, `/jaeger`, `/grafana`, `/opamp`, `/telemetry`, `/profiles`, `/chatbot` | **302 to `/`** (`ReplaceFullPath`) | Operator UIs that upstream's frontend-proxy also serves. flagd-ui can switch failure scenarios on; upstream Grafana gives anonymous users Admin |

A second route on `https-subdomains` sends `www.my-azure-shop.co` to the apex with a 301. Gateway API picks the longest matching prefix, so the blocking rules win over `/`.

**Verified from the internet:** `/` and `/api/products` → 200; every operator prefix → 302 to `/`; `/%67rafana/` and `/./grafana/` → 302 as well (Cilium's Envoy normalises paths before matching); `//grafana/` and `/GRAFANA/` → 308 from the Next.js frontend, ending on the storefront or a storefront 404, never Grafana. Cosmetic finding: Cilium puts `:443` in redirect `Location` headers, while the Gateway API spec says implementations SHOULD omit well-known ports.

**Recorded trade-off:** `/otlp-http/` stays public, otherwise there are no browser spans from real visitors. It's write-only ingest protected by the collector's `memory_limiter`, but anyone can send spans. Blocking it is one line.

### Operator access

Operators reach the blocked UIs through the same `frontend-proxy` with `kubectl port-forward svc/frontend-proxy 8080:8080` over the Bastion tunnel. It needs only Kubernetes RBAC (`pods/portforward`) and exposes nothing. **Verified:** `/jaeger/ui`, `/grafana/`, `/loadgen/` and `/feature/` all returned 200 once the port-forward was ready (11 seconds through the tunnel). Prometheus has its own port-forward. The commands are in [`argocd/README.md`](../../argocd/README.md#public-vs-operator-access).

**Upgrade path (proposed):** a separate internal Gateway (internal load balancer, private DNS, SSO) for operator UIs.

## 9. Egress and private connectivity

```mermaid
flowchart LR
    pod["Pod 10.244.x.y"]
    node["Node 10.50.0.x<br/>Cilium masquerades<br/>(iptables)"]
    dns["CoreDNS → VNet DNS<br/>private zones linked to the VNet"]
    pe["Private endpoints<br/>snet-private-endpoints 10.50.3.0/27"]
    redis["Managed Redis<br/>public access off"]
    eh["Event Hubs<br/>public access off"]
    pg["PostgreSQL<br/>snet-postgres 10.50.2.0/28"]
    lbout["AKS LB outbound<br/>egress public IP"]
    inet["Internet:<br/>ACR, Entra ID, GitHub,<br/>Let's Encrypt, image registries"]

    pod --> node
    pod -.->|"name lookup"| dns
    node --> pe
    pe --> redis
    pe --> eh
    node --> pg
    node --> lbout --> inet
```

- **Pod egress** leaves the overlay through the node: Cilium masquerades pod traffic to the node IP with iptables (**verified:** `Masquerading: IPTables`; `bpf.masquerade` isn't set). Traffic to the internet then leaves through the AKS load balancer's outbound rule and egress IP (`outbound_type = "loadBalancer"`). The VNet only ever sees node IPs.
- **Private endpoints** for Managed Redis and Event Hubs sit in `snet-private-endpoints`, registered in `privatelink.redis.azure.net` and `privatelink.servicebus.windows.net` through DNS zone groups. Clients keep using the services' normal hostnames, which resolve to private IPs inside the VNet.
- **PostgreSQL** uses private access (VNet integration) in its delegated subnet, with its own private DNS zone.
- **Inference:** all three services have public network access disabled, and the shop's traces showed successful calls to their hostnames (`*.redis.azure.net`, `*.postgres.database.azure.com`, `*.servicebus.windows.net`), so the private path and private name resolution worked. How CoreDNS reaches the linked zones (forwarding to the VNet's Azure-provided DNS) is AKS's default and wasn't separately inspected.
- **ACR** is Basic, so it has no private endpoint: nodes pull over its public endpoint with Entra authentication (kubelet AcrPull).
- **The API server** is reachable only through its private endpoint in the node subnet. Bastion is the only path in from outside ([ADR 0003](../decisions/0003-azure-bastion-native-client-access.md)): `az aks bastion tunnel` (or `az network bastion tunnel` plus a kubeconfig edit) points the kubeconfig at `https://localhost:8443` and sets `tls-server-name` to the private FQDN, so the cluster CA and hostname are still verified. kubelogin (`-l azurecli`) supplies Entra tokens; local accounts are disabled, so `get-credentials` hands out no static credential at all.

## 10. Identities end to end

### The building blocks

- **AKS OIDC issuer** (`oidc_issuer_enabled`): publishes the keys Entra uses to validate projected ServiceAccount tokens.
- **AKS Workload ID webhook** (`workload_identity_enabled`): for pods labelled `azure.workload.identity/use: "true"` it injects `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` and a projected token volume `azure-identity-token`.
- **ASO** ([`argocd/values/aso/values.yaml`](../../argocd/values/aso/values.yaml)) authenticates with Workload ID itself (`useWorkloadIdentityAuth`) and installs only the CRDs in its `crdPattern`: `UserAssignedIdentity`, `FederatedIdentityCredential`, `RoleAssignment`, `ManagedCluster`, `RedisEnterpriseDatabaseAccessPolicyAssignment`.
- **The in-repo chart** [`azure-workload-identity`](../../argocd/charts/azure-workload-identity/): one release per identity. Values: `identity` (name, namespace, ServiceAccount), optional `federation.issuer/subject` for external workloads, `roleAssignments`, `redisAccessPolicies`, `clusterOidc.create`, `createNamespace`. Shared per-cluster facts come from [`platform-identities/values-env.yaml`](../../argocd/values/platform-identities/values-env.yaml).

### What the chart renders

```mermaid
flowchart TB
    mc["ManagedCluster mirror<br/>reconcile-policy: skip<br/>(GET only)"]
    oidc[/"ConfigMap cluster-oidc<br/>issuerUrl"/]
    uami["UserAssignedIdentity<br/>id-NAME in rg-platform-sdc-identities<br/>operatorSpec.configMapExpressions"]
    cm[/"ConfigMap NAME-identity<br/>clientId, principalId, tenantId"/]
    fic["FederatedIdentityCredential<br/>issuerFromConfig: cluster-oidc<br/>subject: system:serviceaccount:ns:sa"]
    ra["RoleAssignment<br/>principalIdFromConfig<br/>owner.armId = Terraform-owned scope<br/>namingConvention: stable"]
    rap["RedisEnterpriseDatabaseAccessPolicyAssignment<br/>user.objectIdFromConfig<br/>owner.armId = Redis database"]
    pod["Workload pod<br/>AZURE_CLIENT_ID from ConfigMap"]

    mc --> oidc --> fic
    uami --> cm
    uami --> fic
    cm --> ra
    cm --> rap
    cm --> pod
```

- **The cluster mirror** is a `ManagedCluster` with `serviceoperator.azure.com/reconcile-policy: skip`, so ASO only issues GETs, and exports the OIDC issuer URL into ConfigMap `cluster-oidc`. Federated credentials read it with `issuerFromConfig`, so the issuer is never hard-coded. The template warns never to remove the skip annotation: with `manage`, ASO would PUT a nearly empty spec over the real cluster. **Verified:** `cluster-oidc.issuerUrl` equalled Terraform's `oidc_issuer_url` exactly.
- **ConfigMap exports land in their source's namespace,** which is why each identity's resources live in the workload's namespace. When several identities share a namespace, exactly one creates the mirror (`clusterOidc.create`).
- **Role assignments** take the principal from the identity's ConfigMap (`principalIdFromConfig`) and refer to Terraform-owned scopes by ARM ID, so no mirrors are needed for them. `namingConvention: stable` derives the required GUID name deterministically.
- **External issuers** (GitHub) set `federation.issuer` and `subject` and skip the mirror.

### The identity matrix

| Identity | Namespace / ServiceAccount (or subject) | Permissions | Scope |
|---|---|---|---|
| **Bootstrap (Terraform)** | | | |
| `id-aks-cp-platform-sdc` | AKS control plane | Network Contributor | `snet-aks-nodes` only |
| AKS kubelet identity | nodes | AcrPull | the registry |
| `id-aso-controller-platform-sdc` | `azureserviceoperator-system/azureserviceoperator-default` | Managed Identity Contributor; Reader; ABAC-constrained RBAC Administrator; custom Redis access-policy role | identities RG; platform RG; per scope ([§4](#the-aso-controller-identity-identity-asotf)); the cache |
| **Platform (ASO, [`platform-identities`](../../argocd/apps/platform-identities.yaml))** | | | |
| `id-cert-manager` | `cert-manager/cert-manager` | DNS Zone Contributor | zone `my-azure-shop.co` |
| `id-external-dns` | `external-dns/external-dns` | DNS Zone Contributor; Reader | the zone; `rg-platform-sdc` (its Azure provider lists the group's zones) |
| `id-github-actions-images` | GitHub OIDC, `main` of this repository only | AcrPush | registry `crplatformsdc` |
| **Shop (ASO, [`astronomy-shop-identities`](../../argocd/apps/astronomy-shop-identities.yaml))** | | | |
| `id-cart` | `astronomy-shop/cart` | Redis access policy `default` (data read/write) | the Redis database `default` |
| `id-product-catalog` | `astronomy-shop/product-catalog` | No Azure role; PostgreSQL role `id-product-catalog`: SELECT, UPDATE on schema `catalog` | `astronomy_db` |
| `id-accounting` | `astronomy-shop/accounting` | Azure Event Hubs Data Receiver; PostgreSQL role `id-accounting`: SELECT, INSERT, UPDATE on schema `accounting` | **hub `orders`** (not the namespace); `astronomy_db` |
| `id-checkout` | `astronomy-shop/checkout` | Azure Event Hubs Data Sender | **hub `orders`** |

product-catalog needs UPDATE because upstream's `productCatalogLockContention` fault-injection flag takes an `ACCESS EXCLUSIVE` lock; otherwise it only reads. **Verified:** `az role assignment list` showed exactly the platform identities' assignments above; both PostgreSQL roles had exactly those grants and neither was superuser; the cart's access-policy assignment carried the cart identity's principal ID; after fraud-detection was removed, ASO deleted its identity in Azure and the hub kept exactly two data-plane assignments. The ExternalDNS Reader on the whole resource group is broader than ideal (open item).

### `AZURE_CLIENT_ID` from a ConfigMap, not a ServiceAccount annotation

The usual pattern annotates the ServiceAccount with `azure.workload.identity/client-id`. Here the client ID only exists after ASO creates the identity, and committing it would mean a Git change per deployment. Instead every workload sets:

```yaml
env:
  - name: AZURE_CLIENT_ID
    valueFrom:
      configMapKeyRef:
        name: <name>-identity   # written by ASO
        key: clientId
```

The webhook never overrides an `AZURE_CLIENT_ID` the container already sets (read in the webhook's source during planning). **Verified:** on the cart pod the webhook added the tenant, token file, authority host and token volume, and kept our ConfigMap reference. No ServiceAccount carries the annotation.

### PostgreSQL roles

Entra principals become PostgreSQL roles through SQL (`pgaadauth_create_principal_with_oid`), which has no ARM or ASO equivalent. [`app/postgres/astronomy-db-entra.sql`](../../app/postgres/astronomy-db-entra.sql) is derived from upstream's `init.sql` with the passwords removed: it maps `id-product-catalog` and `id-accounting` to the identities' object IDs (read from their ConfigMaps), creates both schemas and the 10 products in one transaction, and grants each role its own schema only. It's run once as the server's Entra administrator from a short-lived `postgres:17-alpine` pod, with the admin token on stdin, never in the pod spec ([runbook](../../terraform/environments/platform/README.md#managed-data-services-one-time-database-setup)).

### How a pod gets an Entra token

```mermaid
sequenceDiagram
    autonumber
    participant API as AKS API server
    participant WH as Workload ID webhook
    participant K as kubelet
    participant P as Pod (Azure SDK)
    participant E as Microsoft Entra ID
    participant S as Managed service
    API->>WH: create pod with label azure.workload.identity/use
    WH-->>API: inject AZURE_TENANT_ID, AZURE_FEDERATED_TOKEN_FILE,<br/>AZURE_AUTHORITY_HOST, projected token volume<br/>(AZURE_CLIENT_ID from ConfigMap left as is)
    K->>P: mount ServiceAccount token<br/>(issuer = cluster OIDC issuer,<br/>sub = system:serviceaccount:ns:sa,<br/>aud = api://AzureADTokenExchange)
    P->>E: client assertion = that token,<br/>client_id = AZURE_CLIENT_ID, scope = service
    E->>E: validate signature with the issuer's published keys,<br/>match issuer, subject, audience to the<br/>identity's federated credential
    E-->>P: access token for the requested scope
    P->>S: authenticate with the token<br/>(Redis AUTH, PostgreSQL password, Kafka OAUTHBEARER)
```

Scopes used by the modified services: `https://ossrdbms-aad.database.windows.net/.default` for PostgreSQL and `https://<namespace>.servicebus.windows.net/.default` for Event Hubs. Step 5's internal mechanics are Microsoft's documented flow, not observed here. **The whole chain holds no secret:** no keys, passwords or connection strings in Git, pod specs or Kubernetes Secrets. Identity flows from Git (ASO) → ConfigMap → environment → webhook-projected token → Entra.

## 11. The workload deployment pattern

The shop is the [OpenTelemetry Demo](https://github.com/open-telemetry/opentelemetry-demo) 3.1.0 ("Astronomy Shop"), developed by the OpenTelemetry community, deployed with the community chart `opentelemetry-demo` 0.42.8 and our values ([ADR 0001](../decisions/0001-workload-astronomy-shop.md)). Its source is imported under `app/astronomy-shop/` with upstream's LICENSE and notices. Our changes to it are **opt-in Entra authentication per service**, switched on by environment variables so upstream behaviour is unchanged by default: [cart](../../app/astronomy-shop/src/cart/) (Managed Redis), [product-catalog](../../app/astronomy-shop/src/product-catalog/) (PostgreSQL), [accounting](../../app/astronomy-shop/src/accounting/) (PostgreSQL and Event Hubs), [checkout](../../app/astronomy-shop/src/checkout/) (Event Hubs), and [fraud-detection](../../app/astronomy-shop/src/fraud-detection/) (Event Hubs; written but not deployed). The service-by-service analysis is in the [service map](../astronomy-shop/service-map.md).

### The release-wide ServiceAccount problem

Reading the chart's templates (not its values) showed that `templates/component.yaml` puts **every component on one release-wide ServiceAccount**. One ServiceAccount means one federated subject, which would mean one identity holding every service's access. Options considered: Kustomize over the chart, our own manifests for the modified services, or a change upstream. The chosen option keeps the upstream chart unforked:

```mermaid
flowchart LR
    chart["Chart opentelemetry-demo 0.42.8"]
    main["Release astronomy-shop<br/>values.yaml<br/>everything except the 4 services<br/>SA astronomy-shop"]
    base["values-service-release.yaml<br/>every component and sub-chart off"]
    s1["services/cart.yaml"]
    s2["services/product-catalog.yaml"]
    s3["services/accounting.yaml"]
    s4["services/checkout.yaml"]
    r1["Release astronomy-shop-cart<br/>SA cart, Deployment cart, Service cart"]
    r2["Release astronomy-shop-product-catalog"]
    r3["Release astronomy-shop-accounting"]
    r4["Release astronomy-shop-checkout"]

    chart --> main
    chart --> r1 & r2 & r3 & r4
    base --> r1 & r2 & r3 & r4
    s1 --> r1
    s2 --> r2
    s3 --> r3
    s4 --> r4
```

Each per-service release renders only its ServiceAccount, Deployment and Service (product-catalog also its products ConfigMap). Selector labels are only `opentelemetry.io/name: <component>` and the Service names don't change, so releases don't collide and the rest of the shop finds the services as before. `values-service-release.yaml` lists the chart's components; on a chart upgrade, a new component must be added there, or it would be deployed once per service release.

### Trimmed components

Disabled in [`values.yaml`](../../argocd/values/astronomy-shop/values.yaml), because memory, not vCPU, is the constraint on 2 × 16 GiB nodes:

- the AI stack: `agent`, `chatbot`, `mcp`
- `fraud-detection` (owner decision, 2026-12-04: a Kafka consumer that only logs orders)
- `telemetry-docs`, `opamp-server` (firepit is already off upstream), and the `opensearch` sub-chart (Grafana's OpenSearch plugin with it)
- the in-cluster dependencies replaced by managed services: `kafka`, `astronomy-db`, `valkey-cart`

Other changes: the collector runs as **one Deployment** instead of a DaemonSet (node-level presets off); its pipelines are rewired away from the removed backends (logs and profiles to `debug`, extensions `[health_check]`, `kafkametrics` dropped from metrics). Setting the unused exporters to `null` didn't remove them from the render, so their definitions stay but aren't referenced (**unverified at runtime** that the collector ignores them: check its startup log). The browser exporter endpoint points at `https://my-azure-shop.co/otlp-http/v1/traces` instead of upstream's `localhost:8080`, and the load generator runs HTTP users only. A render-based estimate put the deployed shop's memory limits at about 7.6 GiB including Grafana and its sidecars.

### The switch-over to managed services

Each per-service values file sets the same contract:

| Service | Image | Environment |
|---|---|---|
| cart | ACR, commit-SHA tag | `REDIS_AUTH=entra`, `VALKEY_ADDR=<redis host>:10000` |
| product-catalog | ACR, commit-SHA tag | `DB_AUTH=entra`, `DB_HOST`, `DB_NAME=astronomy_db`, `DB_USER=id-product-catalog`, `DB_SSLMODE=require`, `DB_CONNECTION_STRING=""` |
| accounting | ACR, commit-SHA tag | the `DB_*` set with `DB_USER=id-accounting`, plus `KAFKA_AUTH=entra`, `KAFKA_ADDR=<namespace>.servicebus.windows.net:9093` |
| checkout | ACR, commit-SHA tag | `KAFKA_AUTH=entra`, `KAFKA_ADDR` |

All four also set the Workload ID pod label and `AZURE_CLIENT_ID` from their ConfigMap. `DB_CONNECTION_STRING` (upstream's demo password) is blanked. Upstream's `wait-for-valkey-cart`, `wait-for-astronomy-db` and `wait-for-kafka` **init containers are removed** (`initContainers: []`): after the dependencies were gone, any restart would have hung there. That was found after the first sync, not by the render check. Unmodified services keep upstream's `3.1.0-<service>` images.

**Verified end to end:** Jaeger showed `redis` spans to the Managed Redis host and `postgresql` spans to the Flexible Server host with no errors; checkout's `publish orders` and accounting's `receive orders` spans; 30 orders and 60 order items in the `accounting` schema written by `id-accounting`; the 10 products served publicly by product-catalog; 20 pods Running and all shop Applications Synced/Healthy.

## 12. GitHub Actions

[`.github/workflows/astronomy-shop.yml`](../../.github/workflows/astronomy-shop.yml) builds, tests and publishes the four modified services. All other services use upstream images.

```mermaid
flowchart LR
    ev["pull_request / push to main<br/>(path-filtered) / workflow_dispatch"]
    ch["job changes:<br/>dorny/paths-filter per service"]
    mx["job build: matrix of changed services,<br/>fail-fast off"]
    t["unit tests in the Dockerfile's SDK image"]
    b["docker buildx build<br/>upstream Dockerfile and context"]
    l["azure/login with OIDC<br/>(main only)"]
    p["az acr login, docker push<br/>:git-sha"]
    g["Promotion: a reviewed Git change<br/>of the tag in services/SVC.yaml,<br/>then a manual Argo CD sync"]
    ev --> ch --> mx --> t --> b --> l --> p -.-> g
```

- **Triggers:** pull requests and pushes to `main` that touch `app/astronomy-shop/src/{cart,product-catalog,accounting,checkout}/**`, `app/astronomy-shop/pb/**` or the workflow itself; plus `workflow_dispatch` with a JSON list of services or `all`. A change to the workflow or to the shared protos rebuilds all four. `concurrency` cancels superseded runs per ref.
- **Permissions:** `contents: read` at the top; `id-token: write` only on the build job.
- **Tests:** in the same SDK images as the Dockerfiles' build stages: `go test ./...` in `golang:1.27.1-bookworm` for product-catalog and checkout, `dotnet test` in `mcr.microsoft.com/dotnet/sdk:10.0` for cart. Accounting has no unit-test step (`tests=none`). The whole app tree is mounted because the services compile the shared `pb/demo.proto`; mounting only the service directory broke the first cart run.
- **Build:** `docker buildx build` with upstream's Dockerfile and build context, `OTEL_JAVA_AGENT_VERSION` read from upstream's `.env`, and OCI `source` and `revision` labels. The image is tagged with the commit SHA (immutable), and its digest goes into the job summary.
- **Azure access only on `main`:** the login and push steps are skipped for pull requests, and the federated credential's subject matches only `refs/heads/main` of this repository, so a token from any other ref couldn't be exchanged anyway.
- **The identity** is `id-github-actions-images`, created by ASO from [`github-actions-images.yaml`](../../argocd/values/platform-identities/github-actions-images.yaml), holding **AcrPush on the registry and nothing else**.
- **The immutable-subject finding.** The first run failed with `AADSTS700213: No matching federated identity record found`. The token's subject wasn't the documented `repo:<owner>/<repo>:ref:refs/heads/main` but an **ID-qualified** form, `repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`: this repository has `use_immutable_subject: true` in its OIDC customisation. The fix was one line in Git; ASO updated the federated credential in place within about a minute. Lesson: read the claims the token actually carries (`azure/login` prints them) rather than assuming the documented example.
- **Repository variables, not secrets:** `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `ACR_NAME`. None of them is a credential.
- **Supply chain:** every action is pinned to a commit SHA with its version in a comment; the workflow passed `actionlint` (an earlier `eval` of a step output was replaced with a fixed per-kind test command).
- **CI never edits deployment configuration.** Promotion is a separate, reviewed commit of the image tag, then a manual sync.

**Verified:** the second run succeeded for all services and pushed the images to ACR.

**Drift detection** ([`.github/workflows/terraform-drift.yml`](../../.github/workflows/terraform-drift.yml), documented, not active): on weekday mornings it runs `terraform plan -detailed-exitcode -lock=false` against `platform/infra` with a plan-only OIDC identity, and never applies. Drift (exit 2) goes into the job summary and one open GitHub issue labelled `drift`, which the next clean run closes. Every job is skipped until the variable `DRIFT_DETECTION_ENABLED` is `true`. The plan-only identity (Reader, Storage Blob Data Reader on the state container) isn't written yet, so the workflow has never run. Setup steps are in the [runbook](../../terraform/environments/platform/README.md#drift-detection).

## 13. How it came together on 2026-12-04

Times are approximate UTC, from the recorded run.

| Time | Milestone | Outcome |
|---|---|---|
| 11:39–12:07 | **`infra` apply** from a reviewed saved plan | 25 resources. AKS 16 min, Bastion 11 min in parallel, the kube-proxy patch 9.5 min after the cluster |
| 12:07–12:25 | Per-cluster fact (private FQDN) committed, tag `platform-day0`, push; kubeconfig, kubelogin, Bastion tunnel | API reachable with TLS verified; `ds/kube-proxy` NotFound; auto-repair already acting on the NotReady nodes |
| 12:25–12:28 | **`bootstrap` apply** | Cilium 50 s, Argo CD about 2 min, root Application 4 s. Nodes Ready about 2 minutes after Cilium |
| 12:30–13:56 | **Cilium validation** | KPR, no kube-proxy leftovers, WireGuard proven by capture, MTU explained, Hubble; the connectivity test (6/84 flow-assertion failures, no connection failures) |
| ~14:00 | **Handover** | Root, `cilium`, `argocd` adopted; one Cilium rollout from the Helm v3/v4 difference; drift test; `removed` blocks, bootstrap state empty; deletion-safety test |
| ~14:10–16:40 | **Add-ons** | ASO controller identity (Terraform, 8 resources); Gateway API CRDs v1.6.3; cert-manager; the AKS admissions-enforcer ignore; ASO; the identity chart; ExternalDNS; Cilium Gateway API enabled |
| ~16:42–16:50 | **Gateway end to end** | Staging, then production wildcard certificate; ExternalDNS records for a test route; 200 over HTTPS, 301 from HTTP; records deleted with the route |
| ~16:50–17:55 | **Workload inputs** | Shop import (pre-import Gitleaks review, subtree squash); managed services Terraform planned (22 resources) but not yet applied; GitHub identity via ASO; CI green on the second run |
| ~18:00 | **Shop live** through Argo CD | Per-service releases on their own ServiceAccounts; public route tests passed |
| ~18:05–18:50 | **Managed services** | Shop identities (15 ASO resources, Ready in about 40 s); data services applied (PostgreSQL on General Purpose after `RegionalAllocationFailed`); SQL setup; switch-over; init containers removed; fraud-detection removed |
| ~18:54 | **Verification** | Traces to the managed hosts, orders in PostgreSQL, Event Hubs publish/receive spans, operator UIs through port-forward |
| later that night | **Destroy** | The Azure environment was destroyed to stop costs; the state backend was kept |

## 14. Lessons and open items

### Lessons

- **A green apply isn't evidence; the system's state is.** The kube-proxy patch read back as `{}` from ARM and still worked; only `kubectl` could tell.
- **Read the plan, not its summary line.** The resource count was right while one NSG rule differed from Microsoft's required set.
- **Capacity is a deployment-time risk, separate from quota and SKU listings.** PostgreSQL burstable sizes were listed in every zone and still couldn't be allocated. A SKU variable with a documented fallback kept the rollout moving.
- **The Helm engine is part of GitOps parity**, and so is `.Capabilities`: a local `helm template` isn't Argo CD's render. Compare against `helm get manifest`.
- **Install the CNI right after the node pool exists on BYOCNI.** Auto-repair actions, once requested, run to completion even after the nodes become healthy.
- **Upstream charts encode assumptions** (one ServiceAccount for everything) that conflict with least-privilege identity. You find them in the templates, not the values.
- **Removing a dependency isn't just disabling it:** upstream init containers encoded the dependency too. Next time, grep `initContainers` when retiring one.
- **Read what a token actually says** (GitHub's immutable OIDC subject) instead of assuming the documented format.
- **Bootstrap cycles must be broken explicitly** (cert-manager ↔ ASO: an optional ConfigMap reference plus one restart).
- **A change to an Application's own spec needs a root sync; a change to its values needs only an app sync.**
- **A red connectivity test isn't broken connectivity.** Read which assertion failed.

### Open items

| Item | Status |
|---|---|
| checkout's upstream `acks=0` (and Sarama protocol `V3_0_0_0`) on Event Hubs; Microsoft recommends `1` or `all`. Event Hubs closes idle connections after 240 s | Works; undocumented behaviour; watch for silent loss |
| PostgreSQL sessions that outlive the Entra token (> 60 min) with pooled connections | **Unverified**; watch product-catalog and accounting beyond an hour |
| `sslmode=require` (no server certificate verification) → `verify-full` | Open; check the images' CA bundles first |
| Scale PostgreSQL from `GP_Standard_D2ds_v5` down to `B_Standard_B1ms` | When capacity returns |
| ADRs still to write: WireGuard and the service-mesh alternatives, ASO for workload identities, per-cluster facts in Git, managed data services networking and authentication | Planned ([ADR index](../decisions/README.md)) |
| Cilium network policies for the platform and the shop (including a possible L7 policy on frontend-proxy) | Planned |
| Drift-detection workflow in GitHub Actions | Written and documented, inactive: needs the plan-only identity (not written) and `DRIFT_DETECTION_ENABLED=true`; never run |
| ABAC conditions on ASO's delegation not exercised negatively | **Unverified** |
| ASO resources' health in Argo CD (a Lua health check on `Ready` would surface failed identities) | Open |
| ExternalDNS Reader on the whole resource group | Broader than ideal; try a zone filter or cache setting |
| Leftover Helm release Secrets for `cilium` and `argocd` | Owner decision |
| Connectivity-test flow-assertion failures | Re-run the failing subset on a settled cluster |
| `:443` in Cilium's redirect `Location` headers | Cosmetic; test setting `port: 443` explicitly |
| Operator UIs behind an internal Gateway (internal LB, private DNS, SSO) | Proposed upgrade path |
| AppProjects instead of `default` | Not created |
| Node and Kubernetes upgrades | Need a quota increase first: a surge node doesn't fit 10 vCPU ([ADR 0006](../decisions/0006-node-sizing-and-quota.md)) |
| A full redeploy from current `main` | **Not exercised yet** (see below) |

## 15. Cost, destroy and redeploy

### Cost

Prices from the Azure Retail Prices API for Sweden Central, as recorded in the [platform runbook](../../terraform/environments/platform/README.md#cost-retail-prices-api-swedencentral-2026-11-29) and ADRs:

| Item | Price | Billed when |
|---|---|---|
| 2 × `Standard_D4as_v7` nodes | $0.194/h each | Running |
| Bastion Standard | $0.29/h | While it exists (can't be stopped) |
| PostgreSQL `GP_Standard_D2ds_v5` | about $0.19/h (B1ms would be about $0.02/h) | Running (compute can be stopped) |
| Event Hubs Standard, 1 TU | about $0.03/h | Always |
| Managed Redis `Balanced_B0` | about $0.017/h | Always |
| Standard public IPs | $0.005/h each | While allocated |
| ACR Basic | $0.1666/day | Always |
| Node OS disks, load balancer, private endpoints, DNS zones, storage | small; some not retrieved | Always |

That came to **about $1.0/h with everything running** on 2026-12-04, of which about $0.75/h is the cluster plus Bastion. The cheaper overnight mode (cluster stopped, Bastion removed with `enable_bastion = false`) was about $0.05/h before the data services were added. A budget alert (`lab-monthly-100usd`) is in place. After the destroy, only the state storage account remains; its cost wasn't recorded (**not found**).

### How it was destroyed (and the two traps)

**Verified, 2026-12-04, 19:27–19:46 UTC.** No code was changed: the same Terraform, run as a destroy.

1. **Delete what controllers created outside Terraform, through their owner.** ASO had created 7 user-assigned identities in `rg-platform-sdc-identities`, plus their federated credentials, role assignments and the Redis access-policy assignment. Terraform won't delete a resource group that still holds resources it doesn't manage. So the ASO resources (`UserAssignedIdentity`, `FederatedIdentityCredential`, `RoleAssignment`, `RedisEnterpriseDatabaseAccessPolicyAssignment`) were deleted in Kubernetes while the cluster was still up, and ASO removed them in Azure within about a minute. The skip-mode `ManagedCluster` mirrors don't need this, because ASO never deletes a `skip` resource in Azure. DNS records written by ExternalDNS go with the zone.
2. **`terraform plan -destroy -out`, review (54 to destroy, nothing else), apply.**
3. **Trap: the PostgreSQL Entra administrator can't be dropped** once it owns objects. The setup SQL ran as that administrator, so it owns the shop's schemas and tables, and Azure answered `AadAuthPrincipalDropFailed` (`2BP01 ... some objects depend on it`). Deleting the server removes its roles anyway. The fix was `terraform state rm` of that one administrator resource, then a second destroy (10 resources).
4. **Inventory:** `az group list`, `az resource list`, and `az role assignment list --all`. Only the state backend and Azure's automatic `NetworkWatcherRG` remained, with no orphaned role assignments or custom roles, and both Terraform states empty.

The GitHub repository variables (non-secret) were kept. They point at the deleted identity, so CI's push step fails until a redeploy updates `AZURE_CLIENT_ID`.

### Bringing it back

The runbook in [`terraform/environments/platform/README.md`](../../terraform/environments/platform/README.md) covers prerequisites, the infra apply, Bastion access, DNS delegation, Day 0 and the database setup. A recreated environment gets **new values for several per-cluster facts**. The list below is derived from the code; the full redeploy hasn't been exercised yet:

1. **infra apply** with the data-service toggles as desired. Resource names stay the same: the data-service token is derived from the resource group ID, which depends only on the subscription and the group name.
2. **DNS:** a recreated zone may get different name servers. Update the registrar.
3. **Cilium:** write the new private FQDN into `argocd/values/cilium/values-env.yaml`, commit and push.
4. **Day 0:** check out the bootstrap root from tag `platform-day0` (the current root holds only `removed` blocks) and apply it. Note that it reads the **current** values files and `root.yaml` from the working tree: Cilium will start with `gatewayAPI.enabled: true` before the Gateway API CRDs exist. How the operator behaves then (and whether it needs a restart once the CRDs arrive) is **unverified**.
5. **Handover** as in [§5](#5-day-0-and-the-handover-to-argo-cd), then the `removed` blocks again.
6. **ASO:** the controller identity is new, so update `azureClientID` in `argocd/values/aso/values-env.yaml` from the `aso_controller_client_id` output.
7. **Identities:** ASO creates new workload identities with new client IDs. Nothing in Git changes for in-cluster workloads (ConfigMaps), but the GitHub repository variable `AZURE_CLIENT_ID` must be updated for CI.
8. **Images:** the registry is new and empty. Re-run the workflow, then update the image tags in `argocd/values/astronomy-shop/services/` to the new commit SHA (or push images for the pinned SHAs).
9. **PostgreSQL:** run the one-time SQL again with the new principal IDs.
10. Sync the applications in wave order, and **remove Bastion or destroy again when done**: Bastion alone is $0.29/h.

---

Related reading: [root README](../../README.md) · [Phase 1 Cilium lab](../cilium/README.md) · [Argo CD layout](../../argocd/README.md) · [Terraform overview](../../terraform/README.md) · [decision status](../architecture/README.md) · [ADRs](../decisions/README.md)
