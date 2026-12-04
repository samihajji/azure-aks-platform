# Both providers read the dedicated kubeconfig that `az aks bastion tunnel
# --kubeconfig-path` rewrites to https://localhost:<port> with tls-server-name
# set to the private FQDN, and whose exec plugin (kubelogin -l azurecli) gets
# Entra tokens. The tunnel must be open while planning and applying.
provider "helm" {
  kubernetes = {
    config_path = pathexpand(var.kubeconfig_path)
  }
}

provider "kubectl" {
  config_path      = pathexpand(var.kubeconfig_path)
  load_config_file = true
}
