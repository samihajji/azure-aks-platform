# Architecture decision records

Significant decisions are recorded here as short ADRs, one file per decision:

```text
NNNN-short-title.md   e.g. 0001-single-cluster-scope.md
```

Each ADR states:

- **Status:** proposed, accepted, superseded or rejected
- **Context**
- **Decision**
- **Consequences:** including cost and operational impact
- **Evidence:** links to documentation or experiment results

A superseded ADR is kept and linked to the ADR that replaces it.

## Index

| ADR | Decision | Status |
|---|---|---|
| [0001](0001-workload-astronomy-shop.md) | Workload: the OpenTelemetry Astronomy Shop 3.1.0, community Helm chart | Accepted |
| [0002](0002-byocni-upstream-cilium.md) | Platform networking: BYOCNI with upstream Cilium 1.20.5 (supersedes Azure CNI Powered by Cilium) | Accepted |
| [0003](0003-azure-bastion-native-client-access.md) | Private API access through Azure Bastion native-client tunneling (replaces the jumpbox) | Accepted |
| [0004](0004-cilium-gateway-api-not-agc.md) | Ingress: Cilium Gateway API instead of Application Gateway for Containers | Accepted |
| [0005](0005-terraform-bootstrap-argocd-self-management.md) | Day 0 with Terraform, then Argo CD self-management through `removed` blocks | Accepted |
| [0006](0006-node-sizing-and-quota.md) | Node sizing and quota: 2 × Standard_D4as_v7, manual upgrades | Accepted |

Planned, written when their milestone is implemented: WireGuard transparent encryption and the service-mesh alternatives; ASO for workload identities; per-cluster facts in Git; managed data services networking and authentication.

The current decision status is summarised in [`../architecture/`](../architecture/README.md).
