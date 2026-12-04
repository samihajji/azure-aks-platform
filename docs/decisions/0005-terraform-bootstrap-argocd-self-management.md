# 0005. Day 0 with Terraform, then Argo CD self-management

- **Status:** accepted
- **Date:** 2026-11-29

## Context

Nothing schedules on a BYOCNI cluster before a CNI exists, and Argo CD can't install itself. Something outside the cluster has to create the CNI and the GitOps controller. After that, Git should be the only way in-cluster state changes, and Terraform must not keep managing what Argo CD manages. The GitOps Bridge pattern (Terraform outputs injected into Argo CD) isn't used.

## Decision

- **Two Terraform roots on the existing backend:**
  - `terraform/environments/platform/infra` (key `environments/platform-infra.tfstate`): Azure resources only.
  - `terraform/environments/platform/bootstrap` (key `environments/platform-bootstrap.tfstate`): the Day-0 Helm releases (Cilium, then Argo CD) and the root Application, applied once through the Bastion tunnel.

  Reasons for the split:
  - Configuring the Kubernetes and Helm providers from a cluster created in the same apply breaks plan, destroy and recreation.
  - The private API isn't reachable from CI, so only the Azure-only root can be planned in GitHub Actions.
  - The Day-0 install has its own small, separate state, which ends empty after the handover.
- **Parity:** Terraform and Argo CD use the same chart repository, chart version, release name, namespace and values files (same order, no `set` blocks).
- **Handover:**
  1. Child Applications for Cilium and Argo CD, which are multi-source: the upstream chart plus `$values` from this repository.
  2. Compare the manifests rendered by Helm (`helm get manifest`) and by Argo CD.
  3. Sync manually with pruning off and verify adoption (tracking annotation, zero pod restarts).
  4. Terraform gives up ownership with `removed { lifecycle { destroy = false } }` blocks, never `terraform state rm` or `ignore_changes`. Afterwards `terraform state list` in the bootstrap root is empty.
- **Root Application:** it manages its own definition from `argocd/apps/`. Platform Applications have no `resources-finalizer` and use `Delete=false` and manual sync, so deleting an Application object never prunes Cilium or Argo CD.
- **Root Application mechanism (decided 2026-12-03):** `kubectl_manifest` (community provider `alekc/kubectl`) applies `argocd/apps/root.yaml`, the same file the root then manages from Git.
  - Rejected: `kubernetes_manifest`, which needs the Application CRD at plan time and so fails on a fresh cluster.
  - Rejected: the official `argocd-apps` chart. It would need a second copy of the root Application written as Helm values, plus one more Helm release to give up.

## Consequences

- **Helm leftovers:** Helm's release Secrets (`sh.helm.release.v1.<name>.v<N>`) and `meta.helm.sh/*` annotations stay after `removed`. Argo CD ignores them. A later `helm upgrade` by hand would fight Argo CD. Deleting the Secrets is a separate, reviewed step.
- **Non-idempotent chart output must be avoided.** For example Cilium's Hubble certificates use `hubble.tls.auto.method: cronJob`, not the chart default `helm`, which regenerates them on every render.
- **Recovery:**
  - Argo CD broken: render its chart from the same Git revision and apply it through the tunnel (break-glass).
  - Cluster lost: check out the Day-0 revision of `terraform/environments/platform/bootstrap` (git tag `platform-day0`, set before the handover) and apply it against the new cluster with an empty state. Then repeat the handover.

> **Correction (2026-12-03):** an earlier version of this ADR said the empty bootstrap root "can be re-applied unchanged" to rebuild a lost cluster. That's wrong. After the handover its configuration holds only `removed` blocks, which create nothing. Recovery uses the tagged Day-0 revision instead.

## Outcome (2026-12-04)

The handover was carried out on the platform cluster:
- Argo CD adopted the root Application, then `cilium` and `argocd`.
- A drift test (scaling `cilium-operator`) was reverted from Git.
- The `removed` plan read "will no longer be managed by Terraform, but will not be destroyed", with 0 to destroy, and the bootstrap state is now empty.
- Deleting the `cilium` Application object left the CNI untouched; the root re-created it, and it re-adopted the same objects without restarts.

Two differences surfaced in the diffs before syncing:
- **Helm engine:** the Terraform Helm provider (3.3.0, Helm SDK v3.20.2) rendered `--k8s-api-server-urls=` from the chart's null default `k8s.apiServerURLs: ~`. Argo CD 3.6.3 (Helm v4.3.2) doesn't. Adopting removed the empty flag, which rolled the Cilium DaemonSet once (both agents, `maxUnavailable: 2`). **Same chart and values aren't enough; the Helm engine is part of parity.** Compare against `helm get manifest`, not only a local `helm template`.
- **Root Application:** the stored object drops the default `directory.recurse: false`. The redundant line was removed from Git to avoid a permanent diff.

## Evidence

- Argo CD 3.6 docs: *Helm* (rendering with `helm template`, hook mapping), *Resource tracking* (annotation default), *Multiple sources* (`$values`), *Sync options* (`Prune=false`, `Delete=false`), *App deletion* (finalizers).
- HashiCorp: *removed block reference*.
- Cilium 1.20.5 docs: *Troubleshooting Cilium deployed with Argo CD*.
