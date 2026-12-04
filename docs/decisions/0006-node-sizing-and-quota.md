# 0006. Node sizing and quota: 2 × Standard_D4as_v7, upgrades manual

- **Status:** accepted
- **Date:** 2026-11-29 (quota and SKU re-checked 2026-11-30)

## Context

The subscription has a **10 vCPU regional quota** in Sweden Central. The AKS system pool needs at least 2 nodes with at least 4 vCPU / 4 GB each, and B-series isn't allowed. Phase 1 used 2 × `Standard_D4als_v7` (8 GiB each) plus a 2-vCPU jumpbox. The platform has no jumpbox ([ADR 0003](0003-azure-bastion-native-client-access.md)). Its binding constraint is **memory**: the trimmed workload plus add-ons is estimated at 10–11.5 GiB of requests ([ADR 0001](0001-workload-astronomy-shop.md)).

## Decision

- One system pool of **2 × `Standard_D4as_v7`** (4 vCPU, 16 GiB, NVMe, Gen2, $0.194/hour each), with `max_pods = 60`.
- Platform add-ons and the workload share it (`only_critical_addons_enabled = false`).
- OS disk 64 GiB managed; `Dasv7` has no local disk for an ephemeral OS disk.
- Node OS and Kubernetes upgrades are **manual** (`node_os_upgrade_channel = "None"`, no automatic channel).

## Consequences

- **vCPU quota:** 8 of 10 regional vCPU used (`StandardDasv7Family` 0/10 and regional 0/10 before deployment).
- **Allocatable memory:** about 14.6 GiB per node before OS overhead, from kube-reserved min(20 MB × 60 + 50 MB, 25%) = 1,250 MB plus the 100 Mi eviction threshold. About +$1.06/day compared with D4als_v7.
- **Upgrades:** a surge upgrade needs one more 4-vCPU node (12 > 10), and Microsoft Learn states `maxUnavailable` can't be set on system node pools, so upgrades can't run within the current quota. A quota increase (free request) would enable them.
- **Recurring check:** re-check SKU availability and quota before any size change.

## Evidence

```bash
az vm list-usage -l swedencentral -o table          # cores 0/10, StandardDasv7Family 0/10 (2026-11-30)
az vm list-skus -l swedencentral --size Standard_D4as_v7 --all   # no restrictions; 4 vCPU, 16 GB, EphemeralOSDiskSupported False
```

- Microsoft Learn: *Node resource reservations in AKS*; *Configure rolling upgrades for AKS node pools*; *Capacity and cost planning for AKS upgrades*.
- Azure Retail Prices API, Sweden Central, `D4as v7`.
