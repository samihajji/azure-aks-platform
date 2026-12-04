output "argocd_port_forward" {
  description = "Run inside the Bastion tunnel subshell; then open https://localhost:8080 (user admin)."
  value       = "kubectl -n argocd port-forward svc/argocd-server 8080:443"
}

output "argocd_initial_password_command" {
  value = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo"
}
