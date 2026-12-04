# Argo CD

GitOps configuration for the platform cluster. Since 2026-12-04, Argo CD manages Cilium, itself and the root Application from this directory (Synced/Healthy, manual sync). Terraform's Day-0 install has been handed over. The design is recorded in [ADR 0005](../docs/decisions/0005-terraform-bootstrap-argocd-self-management.md).

## Layout

| Path | Purpose |
|---|---|
| `projects/` | AppProjects (`platform`, later `workloads`) |
| `apps/` | One Application per platform component and workload. `apps/root.yaml` is the root Application: Terraform applies that file once on Day 0, and afterwards it manages its own definition from this directory. `cilium.yaml` and `argocd.yaml` adopt the Day-0 Helm releases |
| `values/<component>/values.yaml` | Our Helm values for each upstream chart. **The same files** are read by Terraform on Day 0 and by Argo CD afterwards |
| `values/<component>/values-env.yaml` | Per-cluster, non-secret facts a chart needs (for example Cilium's `k8sServiceHost`, the private API FQDN) |
| `manifests/<component>/` | Plain manifests: ASO identity resources, Gateways and HTTPRoutes, ClusterIssuers, network policies |

`projects/` and `manifests/` are created with their first content. Until then the Day-0 Applications use the `default` project.

## Day 0 → GitOps handover

1. **Day 0, Terraform (`terraform/environments/platform/bootstrap`):** installs Cilium (the cluster has no CNI before this), then Argo CD, then the root Application. Chart versions, release names, namespaces and values files are exactly the ones the Argo CD Applications declare.
2. **Adoption:** the root creates the child Applications. Each upstream chart is consumed directly (multi-source: the chart from its Helm repository plus `$values` from this repository), never vendored.
   - First, compare the manifests Terraform's Helm release produced (`helm get manifest`) with what Argo CD renders.
   - Then sync manually with pruning off.
   - Argo CD stamps its tracking annotation on the existing objects. No pods should restart.
3. **Release:** Terraform gives up its Helm releases and the root Application with `removed { lifecycle { destroy = false } }`. Its bootstrap state ends empty, and nothing in the cluster changes.
4. **From then on**, in-cluster state (Argo CD itself, Cilium, add-ons, the application) changes only through Git, with manual syncs.

**Safety:** platform Applications have no deletion finalizer and use `Delete=false`, so deleting an Application object never removes Cilium or Argo CD from the cluster.

Argo CD renders charts with `helm template`; it never runs `helm install` or `helm upgrade` and doesn't adopt Helm's release records. Those Secrets stay behind after the handover and are cleaned up, if at all, in a separate, reviewed step.
