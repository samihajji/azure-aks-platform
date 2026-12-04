# Handover done on 2026-12-04 (ADR 0005). Argo CD adopted these objects and
# manages them from Git (argocd/apps/{cilium,argocd,root}.yaml).
#
# `removed` with destroy = false makes Terraform forget each resource from its
# state WITHOUT calling the provider's delete: nothing changes in the cluster.
# Helm's own release Secrets (sh.helm.release.v1.<name>.v1) stay behind.
#
# The Day-0 resource blocks live on in git tag `platform-day0`; recovery of a
# lost cluster re-applies that revision against an empty state.
removed {
  from = helm_release.cilium

  lifecycle {
    destroy = false
  }
}

removed {
  from = helm_release.argocd

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubectl_manifest.root

  lifecycle {
    destroy = false
  }
}
