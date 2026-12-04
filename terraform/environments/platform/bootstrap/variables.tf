variable "kubeconfig_path" {
  type        = string
  description = "Kubeconfig rewritten by `az aks bastion tunnel --kubeconfig-path`. Never the default ~/.kube/config."
  default     = "~/.kube/platform.kubeconfig"
}
