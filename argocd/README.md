# Argo CD

GitOps configuration for the platform cluster. Since 2026-12-04, Argo CD manages Cilium, itself and the root Application from this directory (Synced/Healthy, manual sync). Terraform's Day-0 install has been handed over. The design is recorded in [ADR 0005](../docs/decisions/0005-terraform-bootstrap-argocd-self-management.md).

## Layout

| Path | Purpose |
|---|---|
| `apps/` | One Application per platform component and workload. `apps/root.yaml` is the root Application: Terraform applies that file once on Day 0, and afterwards it manages its own definition from this directory. `cilium.yaml` and `argocd.yaml` adopt the Day-0 Helm releases |
| `values/<component>/values.yaml` | Our Helm values for each upstream chart. **The same files** are read by Terraform on Day 0 and by Argo CD afterwards |
| `values/<component>/values-env.yaml` | Per-cluster, non-secret facts a chart needs (for example Cilium's `k8sServiceHost`, the private API FQDN) |
| `manifests/<component>/` | Plain manifests: namespaces, Gateways and HTTPRoutes, ClusterIssuers, ExternalDNS config |
| `charts/azure-workload-identity/` | In-repo chart rendering ASO identity resources (identity, federated credential, role assignments, Redis access policies) |

Every Application uses the `default` project; dedicated AppProjects aren't written yet.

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

## The Astronomy Shop

`apps/astronomy-shop.yaml` deploys the community chart `opentelemetry-demo` 0.42.8 (app 3.1.0) with `values/astronomy-shop/values.yaml`, plus the namespace and public HTTPRoutes from `manifests/astronomy-shop/`. Not run: the AI stack (agent, chatbot, MCP) and fraud-detection.

The chart runs every component on one release-wide ServiceAccount. The four services that get their own Entra workload identity (accounting, cart, checkout, product-catalog) are therefore **separate releases of the same chart**, one Application each:

- Each is `apps/astronomy-shop-<service>.yaml`.
- Each uses the values `values-service-release.yaml` (everything off) plus `services/<service>.yaml` (one component on, with its own ServiceAccount).

Service names don't change, so the rest of the shop finds them as before.

### Public vs operator access

`frontend-proxy` (Envoy) is the demo's single entry point. It also serves the operator UIs under path prefixes. The public HTTPRoute (`manifests/astronomy-shop/httproute-shop.yaml`) passes only the storefront paths: `/`, `/images/`, `/flagservice/` and `/otlp-http/`. It redirects these to the home page: `/feature`, `/loadgen`, `/jaeger`, `/grafana`, `/opamp`, `/telemetry`, `/profiles` and `/chatbot`. `www.` redirects to the apex.

Operators reach the same UIs privately. Run a port-forward through the API server over the Bastion tunnel. Nothing is exposed, and it needs only Kubernetes RBAC (`pods/portforward`) on the namespace:

```bash
# 1. Tunnel to the private API (separate terminal), kubeconfig as in the runbook
az network bastion tunnel -n bas-platform-sdc -g rg-platform-sdc \
  --target-resource-id "$(az aks show -g rg-platform-sdc -n aks-platform-sdc --query id -o tsv)" \
  --resource-port 443 --port 8443
export KUBECONFIG=~/.kube/platform.kubeconfig

# 2. Every operator UI behind frontend-proxy, on one local port
kubectl -n astronomy-shop port-forward svc/frontend-proxy 8080:8080
```

| UI | URL (while the port-forward runs) |
|---|---|
| Storefront (same as public) | http://localhost:8080/ |
| Jaeger (traces) | http://localhost:8080/jaeger/ui |
| Grafana (dashboards; upstream gives anonymous users Admin, which is why it's never public) | http://localhost:8080/grafana/ |
| Locust (load generator) | http://localhost:8080/loadgen/ |
| flagd UI (feature flags, including failure scenarios) | http://localhost:8080/feature/ |
| Prometheus (not behind frontend-proxy) | `kubectl -n astronomy-shop port-forward svc/prometheus 9090:9090`, then http://localhost:9090 |

The URLs are upstream's (`app/astronomy-shop/Makefile`, `run-tests` and `start` targets).
