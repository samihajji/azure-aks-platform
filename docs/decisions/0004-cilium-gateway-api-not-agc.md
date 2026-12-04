# 0004. Ingress: Cilium Gateway API instead of Application Gateway for Containers

- **Status:** accepted. Resolves the open question "who owns the AGC resource" by not adopting AGC.
- **Date:** 2026-11-29

## Context

The intended ingress was Application Gateway for Containers (AGC) with the ALB Controller and Gateway API. AGC proxies requests **directly to pod IPs**. Microsoft Learn documents support for Azure CNI (flat) and Azure CNI Overlay, where AKS extends the overlay routing domain to the AGC subnet. Kubenet is explicitly unsupported and BYOCNI isn't listed. With BYOCNI and Cilium cluster-pool VXLAN ([ADR 0002](0002-byocni-upstream-cilium.md)), pod IPs in `10.244.0.0/16` exist only inside Cilium's overlay, so AGC can't reach them.

## Decision

Use **Cilium's Gateway API implementation**, which is part of the upstream Cilium we already run:

- **CRDs:** Gateway API v1.6.1 standard CRDs (**correction, 2026-12-04:** the pinned and deployed version is v1.6.3, see `argocd/apps/gateway-api-crds.yaml`), including TLSRoute, which Cilium 1.20 requires.
- **Enablement:** `gatewayAPI.enabled: true` in the Cilium values, added through Git after the CRDs exist.
- **Data path:** a `Gateway` gets a `type: LoadBalancer` Service, so the AKS cloud provider adds a public frontend on the cluster's existing Standard Load Balancer. Envoy (cilium-envoy) terminates TLS and routes `HTTPRoute`s.
- **Certificates and DNS:** cert-manager issues them (ACME DNS-01 on Azure DNS with Workload ID), and ExternalDNS publishes the records.
- **Ingress API:** not used.

## Consequences

- **Removed:** no ALB Controller, AGC resource, AGC subnet or AGC identity. The `Microsoft.ServiceNetworking` provider isn't needed.
- **Cost:** one extra public IP and load-balancer rules on the existing LB, instead of AGC's hourly charges. At North Europe rates the AGC components alone were about $0.18/hour; Sweden Central non-WAF prices weren't in the Retail Prices API.
- **Prerequisites:** KPR, L7 proxy, and iptables TPROXY on the nodes (the default `bpf.tproxy=false`).
- **Encryption:** client → LB → node isn't covered by WireGuard; browser TLS ends at the Gateway. Envoy → backend pod on another node is WireGuard-encrypted (Cilium's encryption matrix: "remote Pod via L7 Proxy or L7 Ingress Service").
- **To verify early:** the Azure LB health-probe target for the Gateway Service now that kube-proxy is gone. Cilium offers `kubeProxyReplacementHealthzBindAddr` if a kube-proxy-style healthz port is probed.

## Evidence

- Microsoft Learn: *Container networking with Application Gateway for Containers* (supported CNIs, limitations, FAQ); *AGC FAQ: Kubenet*.
- Cilium 1.20.5 docs: `network/servicemesh/gateway-api/{gateway-api,installation}.rst`; `security/network/encryption-wireguard.rst` (encryption matrix).
