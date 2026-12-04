# Cilium: Phase 1 learning environment

A disposable, private AKS cluster built to understand Cilium and eBPF from the inside. AKS was created with **Bring Your Own CNI** (no network plugin), and **upstream Cilium v1.20.4** was installed and operated directly with Helm. The lab ran in eight stages, from an empty CNI directory to full kube-proxy replacement and the Hubble UI.

**Status (2026-11-17): complete.** The cluster is torn down after wrap-up. Phase 2 uses a new, long-lived cluster that again runs upstream Cilium on BYOCNI ([ADR 0002](../decisions/0002-byocni-upstream-cilium.md)).

![How a packet moves with Cilium and eBPF](../diagrams/cilium.png)

## Start here

If you want to learn from this lab, read in this order:

1. **[Root README](../../README.md):** the project, its phases and the three overview diagrams.
2. **[Sandbox Terraform and runbook](../../terraform/environments/cilium-sandbox/README.md):** what was deployed and why (region, sizes, address plan), how the private API is reached through an SSH tunnel, how Cilium is installed on BYOCNI, and the step-by-step kube-proxy replacement.
3. **This page:** what each stage tested and what it showed.
4. **The files you can run:** the [Helm values](helm/values-1.20.4-byocni.yaml) and the [test manifests](manifests/).

## Cluster at a glance

| | |
|---|---|
| AKS | 1.36.5, private API (no public FQDN), BYOCNI, 2 × `Standard_D4als_v7`, Sweden Central |
| Cilium | v1.20.4 (upstream Helm chart), cluster-pool IPAM `10.244.0.0/16` (one `/24` per node), VXLAN tunnel, MTU 1450, attach mode TCX |
| Services | `10.100.0.0/16`; **kube-proxy removed**, `kubeProxyReplacement: "true"` (socket LB on) |
| L7 / observability | `cilium-envoy` DaemonSet; Hubble with Relay and UI |
| Access | SSH local-forward tunnel through a jumpbox; Entra ID + Azure RBAC (kubelogin) |

## The eight stages

| Stage | Topic | What it showed |
|---|---|---|
| 1 | **Private API access and the empty-CNI state** | A BYOCNI node stays `NotReady` until a CNI exists, and AKS auto-repair reboots, reimages and redeploys it meanwhile. kubectl reaches the private API over an SSH tunnel while TLS stays verified (`tls-server-name`). |
| 2 | **Install, IPAM and the pod datapath** | Pod CIDRs live in `CiliumNode`, not `node.spec.podCIDR`. Each pod gets a `/32` with `cilium_host` as its gateway. Security identities come from labels and stay stable across pod and node churn. |
| 2b | **VXLAN on the wire** | Cross-node traffic is VXLAN (UDP 8472) between node IPs, **and the VNI carries the sender's security identity**. Same-node traffic isn't encapsulated. MTU 1450 gives MSS 1410. |
| 3 | **Services with kube-proxy still present** | Even with `kubeProxyReplacement=false`, **pod → ClusterIP is translated by Cilium eBPF** at the pod's veth: the matching kube-proxy iptables rule counted 0 packets. Host and NodePort traffic still used kube-proxy. |
| 4 | **Network policy** | Kubernetes NetworkPolicy (default deny, DNS allow) and CiliumNetworkPolicy with `toFQDNs` (through the agent's DNS proxy) and L7 HTTP rules (through Envoy: GET 200, POST 403). Policies become per-identity entries in BPF policy maps. |
| 5 | **Hubble CLI** | Flows show *where* a packet was seen (endpoint, overlay, proxy, stack) and *why* (policy verdicts, drop reasons). An L7 rule creates two TCP legs through Envoy; without one there's no HTTP visibility. |
| 6 | **eBPF internals** | BPF map counts reconcile exactly with the CLI views. Conntrack pins the chosen backend per flow. Deleting a pod removes its backend and ipcache entries on **every** node. Service, reverse-NAT and backend IDs are node-local; identities are cluster-wide. |
| 7 | **Kube-proxy replacement (capstone)** | AKS kube-proxy was disabled through AzAPI and Cilium took over every Service type. With socket LB, the backend is chosen at `connect()`: conntrack shows a plain pod → backend flow, yet the application still sees the ClusterIP. The connectivity test passed (82 tests). |
| 8 | **Hubble UI** | Frontend and backend query Relay, which aggregates every node's Hubble server. The UI stays ClusterIP-only and is reached by port-forward over the private tunnel. |

## Lessons worth knowing before you try this

- **Install the CNI right after the cluster exists.** On BYOCNI, AKS auto-repair acts on the `NotReady` nodes within minutes.
- **The pod CIDR must match.** Override Cilium's default `10.0.0.0/8` pool with the AKS `pod_cidr` (`10.244.0.0/16`). It's a BYOCNI prerequisite because the control plane routes to pods.
- **`kubeProxyReplacement=false` doesn't mean Cilium ignores Services.** It still load-balances ClusterIP traffic per packet at the pod's veth.
- **Disabling AKS kube-proxy needs a `-preview` API version.** A stable version accepted the request and silently dropped the property. Verify on the cluster, not from `terraform apply` or the ARM readback.
- **kube-proxy leaves its iptables rules behind** when its DaemonSet is removed. Flush them on each node.
- **Use `helm upgrade -f values.yaml` without `--reuse-values`,** so the values file stays the single source of truth.

## Files in this directory

| Path | Contents |
|---|---|
| [`helm/values-1.20.4-byocni.yaml`](helm/values-1.20.4-byocni.yaml) | The Cilium Helm values used in the lab (BYOCNI, cluster-pool IPAM, VXLAN, KPR, Hubble Relay and UI). Audit the chart defaults with `helm show values cilium/cilium --version 1.20.4`. `k8sServiceHost` is a placeholder: set it to your cluster's private FQDN. |
| [`manifests/`](manifests/) | Test workloads (client and nginx pods, a ClusterIP Service) and the seven network policies used in stage 4. The pod manifest pins node names, so update them for your cluster. |

## Scope

The sandbox runs **upstream open-source Cilium**, installed and configured directly. Hubble is part of upstream Cilium and was enabled through Cilium's own Helm values. Azure's **ACNS** add-on isn't involved. ACNS only becomes relevant on the Phase 2 cluster, where AKS manages Cilium.

**Not covered here:** native routing, Geneve, WireGuard encryption, BGP, XDP acceleration and ClusterMesh. LoadBalancer Services were enabled by kube-proxy replacement but not tested (a public Azure load balancer is billable).

**Evidence standard:** every finding above was checked against command output captured during the lab and against the official Cilium and Microsoft documentation. No performance claims are made, because none were measured.
