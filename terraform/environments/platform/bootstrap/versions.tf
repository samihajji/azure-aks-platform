terraform {
  # `removed` blocks (the handover) need >= 1.7.
  required_version = "~> 1.15"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }

    # Community provider (owner-approved 2026-12-03): applies a manifest at
    # apply time without needing its CRD at plan time, which the hashicorp
    # kubernetes provider's kubernetes_manifest requires.
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 3.0"
    }
  }
}
