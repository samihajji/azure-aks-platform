# Phase 1: Cilium sandbox (disposable)

A **private** AKS cluster created with **Bring Your Own CNI** (`network_plugin = "none"`), on which upstream Cilium is installed and managed with Helm. You reach the API server from WSL through an **SSH local-forward tunnel** to a small jumpbox. No VPN Gateway, no public API endpoint, no `az aks command invoke`, no ACNS, no Argo CD or ASO.

The cluster exists to learn Cilium. It's destroyed once the findings are written up in [`docs/cilium/`](../../../docs/cilium/README.md).

> Status (2026-11-17): **all eight lab stages are complete.** Cilium v1.20.4 runs with full kube-proxy replacement: AKS-managed kube-proxy was disabled through AzAPI ([`kube-proxy.tf`](kube-proxy.tf)), and Cilium handles every Service type in eBPF. Findings are summarised in [`docs/cilium/`](../../../docs/cilium/README.md). The environment is destroyed after wrap-up.
>
> ⚠ **AKS node auto-repair** reboots, reimages and then redeploys nodes that stay NotReady for more than 5 minutes. On BYOCNI that's every node until the CNI is up, so install Cilium promptly after creating the cluster.

## Architecture

```text
 WSL (your laptop)                                  Azure, swedencentral, rg-cilium-sbx-sdc
 ─────────────────                                  ──────────────────────────────────────────────
 kubectl / helm / cilium                            vnet-cilium-sbx-sdc 10.40.0.0/16
   │  https://127.0.0.1:8443                         ├─ snet-jumpbox 10.40.1.0/27
   │  (TLS SNI/verify = AKS private FQDN)            │    └─ vm-jump-…  ◄── SSH :22 only from your /32
   ▼                                                 │         │  (NSG on NIC; static Standard public IP)
 ssh -L 127.0.0.1:8443:<private-fqdn>:443 ──────────►│         │
                                                     │         ▼  TCP to <private-fqdn>:443
                                                     ├─ snet-aks-nodes 10.40.0.0/24
                                                     │    ├─ node 1  (Cilium agent, pods 10.244.x.0/24)
                                                     │    └─ node 2
                                                     └─ private endpoint for the AKS API server
                                                          (privatelink.swedencentral.azmk8s.io, AKS-managed DNS zone)
```

Three separate layers, which are easy to mix up:

| Layer | What does it | What it proves |
|---|---|---|
| **Network transport** | SSH tunnel: your laptop → jumpbox → API server's private IP | You can *reach* the endpoint |
| **Authentication** | `kubelogin` gets a Microsoft Entra ID token for *you* (Azure CLI login) | *Who* you are |
| **Authorization** | Azure RBAC for Kubernetes (`Azure Kubernetes Service RBAC Cluster Admin` role) | What you may *do* |

The tunnel gives no permissions. Without the role, a reachable API server still answers `403 Forbidden`.

## What Terraform creates

| File | Resources | Why |
|---|---|---|
| `network.tf` | Resource group, VNet, `snet-aks-nodes`, `snet-jumpbox` | The root owns the network; modules receive subnet IDs |
| `identity.tf` | User-assigned identity for the AKS control plane, plus **Network Contributor on the node subnet only** | Microsoft's documented minimum for a BYO subnet. User-assigned, so the grant exists *before* AKS uses the subnet |
| `identity.tf` | Your user: **Cluster User Role** (download the kubeconfig) and **RBAC Cluster Admin** (act inside Kubernetes), both scoped to this cluster | Entra ID-only cluster, no local admin account |
| `aks.tf` | AKS: private API, BYOCNI, 2× `Standard_D4als_v7` system nodes, Entra ID + Azure RBAC, local accounts off, run-command off, automatic upgrades off | See the sizing section below |
| `jumpbox.tf` | `module "jumpbox"` with `count = var.enable_jumpbox ? 1 : 0` | Reusable module (the platform cluster uses Azure Bastion instead) |

AKS also creates `rg-cilium-sbx-sdc-nodes`, which holds the VM scale set, Load Balancer, egress public IP, NICs and the private DNS zone. Don't manage that group yourself.

### Why these sizes (summary)

The decision record is summarised in [docs/architecture/README.md](../../../docs/architecture/README.md).

- **Region:** Sweden Central. North Europe offered this subscription no general-purpose VM sizes at all, and West Europe rejects new tenants.
- **Quota:** 10 regional vCPU after the pay-as-you-go upgrade. 2 nodes × 4 vCPU plus a 2-vCPU jumpbox = **10**, the whole quota.
- **System pool:** AKS documents ≥2 nodes and ≥4 vCPU/4 GB per node, and doesn't support B-series. `D4als_v7` (4 vCPU, 8 GB) is the cheapest size that's offered *and* has family quota.
- **Jumpbox:** B-series is either not offered or has 0 quota here, so it uses `D2als_v7`. v7 sizes are **NVMe-only and Gen2-only**, hence `disk_controller_type = "NVMe"` and the Ubuntu 24.04 Gen2 image, which supports NVMe and Trusted Launch.
- **Upgrades:** off (`node_os_upgrade_channel = "None"`, no automatic upgrade channel). A surge node would need 4 more vCPU, which the quota doesn't have. That's fine for a 3–5 day disposable cluster.

## Address plan

| Range | Use | Notes |
|---|---|---|
| `10.40.0.0/16` | VNet | |
| `10.40.0.0/24` | AKS nodes | 251 usable addresses. Pods don't use VNet IPs with BYOCNI overlay |
| `10.40.1.0/27` | Jumpbox | 27 usable addresses |
| `10.244.0.0/16` | Pod CIDR (AKS `pod_cidr`, and Cilium's IPAM pool) | Must match Cilium's Helm values (see the install step) |
| `10.100.0.0/16` | Kubernetes Services | Virtual; never on the wire as a route |
| `10.100.0.10` | CoreDNS Service IP | Inside the service range |

No P2S pool and no `GatewaySubnet`.

**Overlap check (2026-11-15):** WSL eth0 `172.19.144.0/20`; Docker `172.17.0.0/16`, `172.18.0.0/16`, `172.21.0.0/16`; minikube `192.168.49.0/24`; home LAN 192.168.x.x. None of these overlap the plan.

AKS also reserves `169.254.0.0/16`, `172.30.0.0/16`, `172.31.0.0/16` and `192.0.2.0/24`, and none of those are used either. The SSH tunnel doesn't route any of these ranges to your laptop, so overlap matters mainly for future hub/spoke or VPN designs.

## Prerequisites (WSL)

- `az` (logged in), `terraform` ~1.15 and `kubectl`. All three are installed today.
- **Still to install:** `kubelogin`, `helm`, the `cilium` CLI and the `hubble` CLI. Use each project's official release instructions, and pin and record the versions you install.
- A dedicated SSH key pair, which you create. **The private key never leaves `~/.ssh` and never enters Git:**
  ```bash
  ssh-keygen -t ed25519 -f ~/.ssh/cilium-jumpbox -C "cilium-jumpbox $(date +%F)"
  ```
- Your current public IPv4, which goes in `admin_source_cidr` as `/32`.

## Deploy (only after reviewing the plan)

```bash
cd terraform/environments/cilium-sandbox
cp terraform.tfvars.example terraform.tfvars   # fill in: subscription, public key, your /32
terraform init                                 # remote backend, key environments/cilium-sandbox.tfstate
terraform fmt -check && terraform validate
terraform plan -out=tfplan                     # expect 15 to add with the jumpbox on; nothing in rg-tfstate-neu
terraform apply tfplan
```

After apply, the nodes are **NotReady**. That's expected: BYOCNI means there's no CNI until you install Cilium.

## Daily operations

| Goal | How | Still billed |
|---|---|---|
| Remove the jumpbox for the night | `enable_jumpbox = false`, then `terraform plan` (expect **only** `module.jumpbox[0].*` destroyed), then `apply` | Nothing for the jumpbox |
| Bring it back | `enable_jumpbox = true`, then `plan` and `apply`. **The public IP changes**, so re-run `terraform output ssh_tunnel_command`. Update `admin_source_cidr` if your home IP changed | |
| Pause the cluster | `az aks stop -g rg-cilium-sbx-sdc -n aks-cilium-sbx-sdc` / `az aks start …` | OS disks and the AKS egress IP |
| End of lab | `terraform destroy` for this root only. Never touch `bootstrap/state-storage` | Nothing |

`az aks stop` changes power state outside Terraform. That's expected, and Terraform doesn't manage the power state. Don't use `terraform destroy -target` as an on/off switch; use the variable.

## Private API access runbook (manual, on purpose)

```bash
RG=$(terraform output -raw resource_group_name)
AKS=$(terraform output -raw cluster_name)
KCFG=~/.kube/cilium-sandbox.kubeconfig        # dedicated file; never your default ~/.kube/config
```

**1. Get user credentials into a dedicated kubeconfig.** Local accounts are disabled, so `--admin` won't work. That's deliberate.
```bash
az aks get-credentials -g "$RG" -n "$AKS" --file "$KCFG"
```

**2. Switch the exec plugin to Azure CLI login**, so `kubelogin` reuses your `az login` session instead of a device-code prompt:
```bash
kubelogin convert-kubeconfig -l azurecli --kubeconfig "$KCFG"
```

**3. Find the private FQDN.** This is an ARM query and works from anywhere:
```bash
FQDN=$(az aks show -g "$RG" -n "$AKS" --query privateFqdn -o tsv); echo "$FQDN"
```

**4. Start the tunnel** in a separate terminal and keep it open. It binds to **127.0.0.1**, never `0.0.0.0`:
```bash
ssh -N -T \
  -L 127.0.0.1:8443:"$FQDN":443 \
  -i ~/.ssh/cilium-jumpbox \
  -o IdentitiesOnly=yes \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 \
  labadmin@"$(terraform output -raw jumpbox_public_ip)"
```
- `-N`: no remote command. `-T`: no TTY.
- `-L`: the jumpbox, not your laptop, resolves `$FQDN` (through the AKS private DNS zone linked to the VNet) and connects to it.
- `ExitOnForwardFailure`: fail loudly if port 8443 is already in use.
- **First connection to a new jumpbox:** verify the host key out-of-band before typing `yes`. For example, `az vm run-command invoke -g rg-cilium-sbx-sdc -n vm-jump-cilium-sbx-sdc --command-id RunShellScript --scripts "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"` prints the fingerprint through the Azure control plane. It's a VM feature, unrelated to the disabled `az aks command invoke`.
- **SSH times out?** Your public IP has probably changed and the NSG is dropping you. Update `admin_source_cidr`, then plan and apply. Only the NSG rule changes.

**5. Point kubectl at the tunnel *without* weakening TLS.** The API server's certificate is issued for `$FQDN`, not for `127.0.0.1`. `tls-server-name` tells kubectl to send that name in SNI and verify the certificate against it, while still trusting the cluster CA already in the file.
```bash
CLUSTER=$(kubectl config view --kubeconfig "$KCFG" -o jsonpath='{.clusters[0].name}')
kubectl config set-cluster "$CLUSTER" --kubeconfig "$KCFG" \
  --server=https://127.0.0.1:8443 \
  --tls-server-name="$FQDN"
```
Never use `insecure-skip-tls-verify`. The `certificate-authority-data` stays as it is.

**6. Test:**
```bash
export KUBECONFIG="$KCFG"
kubectl get --raw='/readyz?verbose'   # transport + TLS + Entra token + RBAC all working
kubectl get nodes -o wide             # NotReady until Cilium is installed
```

Reading failures:
- connection refused → the tunnel isn't up
- x509 / certificate error → `tls-server-name` is wrong
- 401 → token problem (`az login`, kubelogin)
- 403 → missing role or not yet propagated

## Installing Cilium (BYOCNI)

**Pinned:** Cilium **v1.20.4**. It's the current stable release, its docs list Kubernetes 1.36 as e2e-tested, and it needs kernel ≥ 5.10 (the nodes run 6.8.0-1073-azure).

**Reviewed values:** [`docs/cilium/helm/values-1.20.4-byocni.yaml`](../../../docs/cilium/helm/values-1.20.4-byocni.yaml). Every setting is explicit and commented, with sources.

### Auditing chart defaults without vendoring the chart

Don't download and untar the chart to read it. Ask Helm for the exact defaults of the pinned version and diff your values against them:

```bash
helm repo add cilium https://helm.cilium.io && helm repo update cilium
helm show values cilium/cilium --version 1.20.4 > /tmp/cilium-1.20.4-defaults.yaml   # the chart's values.yaml
helm show chart  cilium/cilium --version 1.20.4                                       # chart metadata (version, appVersion)

# render locally with your values; nothing is sent to the cluster
helm template cilium cilium/cilium --version 1.20.4 -n kube-system \
  -f docs/cilium/helm/values-1.20.4-byocni.yaml > /tmp/cilium-rendered.yaml
grep -E 'cluster-pool-ipv4-cidr|routing-mode|tunnel-protocol|kube-proxy-replacement|write-cni-conf-when-ready|cni-exclusive' /tmp/cilium-rendered.yaml
```

- The defaults file is generated on demand, so it isn't committed. It can be regenerated at any time for the pinned version.
- Only *your* overrides (the values file) live in Git.
- The rendered manifest is a pre-install review artefact. Check the ConfigMap it produces for the IPAM pool, routing mode, tunnel protocol and kube-proxy replacement setting.

**Example finding from this audit:** the chart default `ipam.operator.clusterPoolIPv4PodCIDRList: ["10.0.0.0/8"]` overlaps this lab's address plan, including the VNet, its subnets and the Service range. It must be overridden to `10.244.0.0/16`, the AKS `pod_cidr`. Microsoft's BYOCNI prerequisite requires that pod CIDR because the AKS control plane uses it to route to pods. While kube-proxy is present, it also uses that range (`--cluster-cidr=10.244.0.0/16 --detect-local-mode=ClusterCIDR`).

### Install

```bash
export KUBECONFIG=~/.kube/cilium-sandbox.kubeconfig     # tunnel must be up
helm install cilium cilium/cilium --version 1.20.4 \
  --namespace kube-system \
  -f docs/cilium/helm/values-1.20.4-byocni.yaml
cilium status --wait
kubectl get nodes -o wide
kubectl get ciliumnodes -o custom-columns=NODE:.metadata.name,PODCIDR:.spec.ipam.podCIDRs
```

- `aksbyocni.enabled=true` is only for clusters created with `network_plugin = "none"`. Cilium's docs state that installing Cilium with Helm isn't supported on "Azure CNI Powered by Cilium" clusters.
- kube-proxy stays **enabled** for the first pass. It was replaced later (see [Kube-proxy replacement](#kube-proxy-replacement-done)).
- Record evidence: the Cilium version, the values file, `cilium status`, `kubectl get nodes` and the CiliumNode pod CIDRs.

### AKS node auto-repair before the CNI is installed

Until Cilium is up, both nodes report `NotReady` (`cni plugin not initialized`). **AKS node auto-repair** treats a node that's NotReady for more than 5 minutes as unhealthy. It escalates through **reboot → reimage → redeploy**, and logs `NodeRebootStart`, `NodeReimageStart`, `NodeRedeployStart` and `NodeDrainError` events (the drain error comes from the konnectivity-agent PodDisruptionBudget). On BYOCNI this is **expected and harmless to the lab**, but it has consequences:

- Anything you inspect or change on a node before installing Cilium can be wiped by a reimage.
- A repair action can coincide with the first minutes of the install. If an agent pod restarts or a node briefly disappears, wait for `cilium status --wait` to settle before you draw conclusions.
- It stops once the nodes become `Ready`. This lab observed the full reboot → reimage → redeploy sequence before Cilium was installed.

Practical rule: **install the CNI soon after `terraform apply`**.

## Learning plan

1. Inspect the CNI binary and config on a node (`/opt/cni/bin`, `/etc/cni/net.d`) and the kubelet → CRI → CNI flow, before and after Cilium.
2. Install upstream Cilium with Helm using the BYOCNI settings above.
3. Separate the roles of the CNI plugin, the `cilium` agent DaemonSet and `cilium-operator` (IPAM, CRDs).
4. Run pods on the **same node** and on **different nodes**, and compare packet paths: veth/eBPF on one node versus the tunnel (VXLAN by default) across nodes. Capture both.
5. Test ClusterIP Services and their EndpointSlices.
6. **kube-proxy baseline:** AKS still runs its kube-proxy DaemonSet. Identify which kube-proxy backend is actually in use (iptables, IPVS or nftables are all possible) and compare it with what Cilium programs into its BPF service maps.
7. **Kube-proxy replacement** (done): the preview `KubeProxyConfigurationPreview` feature plus AzAPI, because **azurerm v5.13 exposes no kube-proxy setting**. See below.
8. Kubernetes `NetworkPolicy` and `CiliumNetworkPolicy` (identity-based).
9. Hubble (upstream, part of Cilium; no ACNS): flows, drops, policy verdicts.
10. Optional: WireGuard transparent encryption.
11. Write up diagrams, command outputs, version pins and limitations in `docs/cilium/`.

**Accuracy rules for the write-up:**
- `network_plugin = "none"` means BYOCNI only; it does **not** disable kube-proxy.
- The Kubernetes Service abstraction isn't tied to kube-proxy: Cilium maintains BPF service maps, and uses socket-level load balancing on supported paths.
- Make no performance claims without your own measurement.

### Kube-proxy replacement (done)

Two independently owned components have to change. **AKS** owns the kube-proxy DaemonSet; **you** own the Cilium Helm release.

1. **Give Cilium a direct API endpoint first.** Set `k8sServiceHost` to the cluster's private FQDN (`az aks show … --query privateFqdn`) and `k8sServicePort: 443`, then upgrade the release. Without kube-proxy, the `kubernetes` ClusterIP can't bootstrap the agent. Check from a node debug pod that the FQDN resolves (Azure DNS, `168.63.129.16`) and that `/version` answers (401 is fine).
2. **Register the preview:** `az feature register --namespace Microsoft.ContainerService --name KubeProxyConfigurationPreview`, wait for `Registered`, then `az provider register -n Microsoft.ContainerService`.
3. **Disable AKS kube-proxy** with [`kube-proxy.tf`](kube-proxy.tf) (`azapi_update_resource`, `networkProfile.kubeProxyConfig.enabled = false`). Plan, review, apply. Confirm with `kubectl -n kube-system get ds kube-proxy` → `NotFound`.
4. **Enable Cilium KPR:** `kubeProxyReplacement: "true"` in the values file, then `helm upgrade … -f <values>` **without** `--reuse-values`.
5. **Flush the leftover rules** on each node (`kubectl debug node/<node> --profile=sysadmin`, `chroot /host`): `iptables-save | grep -v KUBE | iptables-restore`. kube-proxy doesn't remove its rules when its pod goes away. Kubelet recreates its own few `KUBE-*` chains afterwards.
6. **Verify:** `cilium-dbg status --verbose` shows `KubeProxyReplacement: True` and `Socket LB: Enabled`, and `cilium connectivity test` passes.

**Lessons:**
- **The API version must be a `-preview` one.** `kubeProxyConfig` exists only in the preview managed-cluster schemas. A stable version (`2026-08-01`) accepted the PUT, reported success and **silently dropped the property**.
- **Don't trust the readback alone.** After a successful disable, a preview GET returns `"kubeProxyConfig": {}`, with `enabled: false` omitted. Check the cluster itself.
- **`azapi_update_resource` is patch-and-forget.** Removing it doesn't restore kube-proxy. To roll back, apply `enabled = true` first, then remove the resource, and set `kubeProxyReplacement: "false"` again.

## Limitations and support boundary

- **BYOCNI:** Microsoft support excludes CNI-related issues (most pod-to-pod traffic), so Cilium problems are self-supported.
- **Public IP on the jumpbox:** lab mode only. SSH is limited to one `/32` and key-only login, but this is **not a production bastion pattern**.
- **Enterprise alternative (not built here):** hub/spoke VNets, VPN Gateway or ExpressRoute, private DNS zones with Azure DNS Private Resolver, and private-only administration or Azure Bastion.

## Cost drivers (list prices, swedencentral, 2026-11-15)

| Item | Price | Billed when |
|---|---|---|
| 2× `D4als_v7` nodes | $0.172/h each | Running |
| Jumpbox `D2als_v7` | $0.086/h | Running |
| Node OS disks, 64 GB managed: P6 $11.23/mo each if AKS picks Premium SSD (expected for this size; check after apply) | ~$0.015/h each | Always, until destroyed |
| Jumpbox OS disk, 30 GB Standard_LRS (S4) | $1.54/mo | Until the jumpbox is removed |
| Standard public IPs (jumpbox + AKS egress) | $0.005/h each | Always, even when unattached |
| Standard Load Balancer (AKS egress) | not retrieved from the price API; check the pricing page | Always |
| AKS control plane (Free pricing tier, no uptime SLA) | no hourly charge | — |

That's about **$0.47/h while running** (≈$11/day), and about **$0.05/h idle** with the cluster stopped and the jumpbox removed. The Load Balancer isn't included. Subscription budget alert `lab-monthly-100usd` fires at 50%/100% actual and 80% forecast.
