# Day-0 bootstrap of the platform cluster (ADR 0005):
#   1. Cilium: nothing schedules on a BYOCNI cluster before a CNI exists.
#   2. Argo CD.
#   3. The root Application, which creates the child Applications that adopt
#      both releases from Git.
# Chart repository, version, release name, namespace and values files are
# EXACTLY those in argocd/apps/{cilium,argocd}.yaml, in the same order, with no
# `set` blocks, so Argo CD renders the same manifests and adoption is a no-op.
#
# Handover: once Argo CD has adopted everything, these three resource blocks are
# replaced by `removed { lifecycle { destroy = false } }` blocks (see README).

locals {
  argocd_dir = "${path.module}/../../../../argocd"

  cilium_values = [
    file("${local.argocd_dir}/values/cilium/values.yaml"),
    file("${local.argocd_dir}/values/cilium/values-env.yaml"),
  ]
  cilium_env = yamldecode(file("${local.argocd_dir}/values/cilium/values-env.yaml"))
}

resource "helm_release" "cilium" {
  name       = "cilium"
  namespace  = "kube-system"
  repository = "https://helm.cilium.io"
  chart      = "cilium"
  version    = "1.20.5"

  values = local.cilium_values

  wait    = true
  timeout = 1200 # nodes may be mid-reboot/reimage by AKS auto-repair while NotReady

  lifecycle {
    precondition {
      condition     = can(regex("\\.azmk8s\\.io$", local.cilium_env.k8sServiceHost))
      error_message = "Set k8sServiceHost in argocd/values/cilium/values-env.yaml to the AKS private FQDN (terraform output -raw aks_private_fqdn in the infra root)."
    }
  }
}

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.0"

  values = [file("${local.argocd_dir}/values/argocd/values.yaml")]

  wait    = true
  timeout = 900

  depends_on = [helm_release.cilium]
}

# The same file Argo CD later reads from Git, byte for byte.
resource "kubectl_manifest" "root" {
  yaml_body = file("${local.argocd_dir}/apps/root.yaml")

  depends_on = [helm_release.argocd]
}
