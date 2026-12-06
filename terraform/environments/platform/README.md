# Phase 2: platform cluster

The long-lived platform cluster: a **private AKS cluster with Bring Your Own CNI**, on which upstream **Cilium 1.20.5** (kube-proxy replacement, WireGuard, Hubble, Gateway API) is installed by Terraform on Day 0 and then managed by Argo CD. The API server is reached only through **Azure Bastion**.

> **Status (2026-12-04): deployed, verified, then destroyed the same night** (two destroy runs; see [the platform guide](../../../docs/platform/README.md#15-cost-destroy-and-redeploy)). The state backend is kept; the history below describes the deployment.
> - `infra/` is applied: 25 resources, 28 min.
> - `bootstrap/` installed Cilium 1.20.5, Argo CD 3.6.3 and the root Application (3 min), then **handed them over to Argo CD**. Its state is now empty; the Day-0 configuration is kept at tag `platform-day0`.
> - Verified on the cluster: kube-proxy absent, Cilium kube-proxy replacement active, WireGuard encrypting cross-node pod traffic (packet captures), Hubble flows.

Decisions behind this design: [ADR 0002](../../../docs/decisions/0002-byocni-upstream-cilium.md) (BYOCNI + upstream Cilium), [0003](../../../docs/decisions/0003-azure-bastion-native-client-access.md) (Bastion), [0004](../../../docs/decisions/0004-cilium-gateway-api-not-agc.md) (Cilium Gateway API, no AGC), [0005](../../../docs/decisions/0005-terraform-bootstrap-argocd-self-management.md) (two roots and the Argo CD handover), [0006](../../../docs/decisions/0006-node-sizing-and-quota.md) (node size and quota).

## Two roots

| Root | State key | Owns | Reaches the cluster API? |
|---|---|---|---|
| [`infra/`](infra/) | `environments/platform-infra.tfstate` | Azure resources: resource group, VNet and subnets, AKS (with kube-proxy disabled), Bastion, ACR, DNS zone, operator and kubelet role assignments | No. It can be planned from anywhere with Azure access, including CI |
| [`bootstrap/`](bootstrap/) | `environments/platform-bootstrap.tfstate` | The Day-0 Helm releases (Cilium, then Argo CD) and the root Application. **Empty after the handover** to Argo CD | Yes, through the Bastion tunnel |

Both use the existing Entra-only backend `sttfstateneu001lab/tfstate` in North Europe. The backend itself is never recreated or moved.

## Architecture

```text
 WSL (operator)                                     Azure, swedencentral, rg-platform-sdc
 ──────────────                                     ─────────────────────────────────────────────────
 kubectl / helm / terraform                         vnet-platform-sdc 10.50.0.0/16
   │ https://localhost:8443                          ├─ AzureBastionSubnet 10.50.1.0/26
   │ (tls-server-name = AKS private FQDN)            │    └─ bas-platform-sdc (Standard, tunneling, IP connect)
   ▼                                                 │          │  TCP 443 to the API private endpoint
 az aks bastion tunnel ── Entra ID + RBAC ──────────►│          ▼
                                                     ├─ snet-aks-nodes 10.50.0.0/24
                                                     │    ├─ node 1 ┐ 2 × Standard_D4as_v7, AKS 1.36.5,
                                                     │    ├─ node 2 ┘ BYOCNI, no kube-proxy
                                                     │    └─ private endpoint for the API server
                                                     │       (privatelink.swedencentral.azmk8s.io, AKS-managed zone)
                                                     ├─ snet-postgres 10.50.2.0/28 (delegated), snet-private-endpoints 10.50.3.0/27 (enable_* toggles)
 crplatformsdc.azurecr.io  (ACR Basic; kubelet AcrPull)
 my-azure-shop.co          (Azure DNS zone; delegated at the registrar)
```

## What `infra/` creates

| File | Resources | Why |
|---|---|---|
| `network.tf` | Resource group, VNet, `snet-aks-nodes`, `AzureBastionSubnet` | The root owns the address plan; modules receive subnet IDs |
| `aks.tf` → [`modules/aks-byocni`](../../modules/aks-byocni/) | Control-plane UAMI + **Network Contributor on the node subnet only**; private BYOCNI AKS with OIDC issuer and Workload ID; AzAPI patch that disables kube-proxy | See the module header for every setting |
| `aks.tf` | Operator: *AKS Cluster User Role* and *AKS RBAC Cluster Admin*, scoped to the cluster | Entra ID-only cluster, no local admin account |
| `bastion.tf` → [`modules/bastion`](../../modules/bastion/) | NSG with the 8 documented Bastion rules, public IP, Bastion Standard (`tunneling_enabled`, `ip_connect_enabled`) | `count = var.enable_bastion ? 1 : 0` |
| `acr.tf` | ACR Basic (no admin user, no anonymous pull); kubelet identity *AcrPull* | Images we build; the kubelet pulls them |
| `dns.tf` | Public DNS zone `my-azure-shop.co` | ExternalDNS and cert-manager manage records inside it later |
| `data-network.tf` | `snet-postgres` (delegated, /28), `snet-private-endpoints` (/27), private DNS zones `privatelink.redis.azure.net`, `privatelink.servicebus.windows.net`, `platform-sdc.private.postgres.database.azure.com`, linked to the VNet | Every data service is private; pods reach them through the node |
| `data-redis.tf` | Azure Managed Redis `Balanced_B0`, no HA, public access off, access keys off (Entra only), private endpoint | cart (`enable_redis`) |
| `data-postgres.tf` | PostgreSQL Flexible Server `GP_Standard_D2ds_v5` (intended `B_Standard_B1ms`; burstable capacity was unavailable on 2026-12-04), v17, VNet-integrated, password auth off, Entra admin = operator, database `astronomy_db`, `pg_stat_statements` allowed | product-catalog, accounting (`enable_postgres`) |
| `data-eventhubs.tf` | Event Hubs Standard (Kafka endpoint), local/SAS auth off, public access off, private endpoint, hub `orders`, consumer group `accounting` | checkout produces, accounting consumes (`enable_eventhubs`) |
| `identity-aso.tf` | ASO controller identity and its constrained permissions (see the file header), including Event Hubs data roles and a custom role limited to Redis access-policy assignments | ASO creates the workload identities from Git |

AKS also creates `rg-platform-sdc-nodes` (VM scale set, load balancer, egress public IP, the API private DNS zone, the kubelet identity). Don't manage that group yourself.

**Key AKS settings** (all in [`modules/aks-byocni/main.tf`](../../modules/aks-byocni/main.tf)):
- `network_plugin = "none"`, `pod_cidr = 10.244.0.0/16`.
- Private API with no public FQDN; `run_command_enabled = false`.
- `local_account_disabled`, Azure RBAC; `oidc_issuer_enabled` and `workload_identity_enabled`.
- Only the Azure Disk CSI driver (file, blob and snapshot controller are off to save memory).
- `max_pods = 60`; manual upgrades.
- kube-proxy disabled through `Microsoft.ContainerService/managedClusters@2026-09-02-preview`. The property is absent from stable `2026-09-01`, and in Phase 1 a stable version silently dropped it.

## Address plan

| Range | Use |
|---|---|
| `10.50.0.0/16` | VNet (distinct from the sandbox's `10.40.0.0/16`) |
| `10.50.0.0/24` | AKS nodes and the API private endpoint |
| `10.50.1.0/26` | `AzureBastionSubnet` (name and /26 minimum are mandatory) |
| `10.50.2.0/28` | PostgreSQL Flexible Server (delegated subnet, with `enable_postgres`) |
| `10.50.3.0/27` | Private endpoints: Managed Redis, Event Hubs |
| `10.244.0.0/16` | Pod CIDR (AKS `pod_cidr` = Cilium cluster-pool) |
| `10.100.0.0/16`, `10.100.0.10` | Services, CoreDNS |

The Phase 1 overlap check (WSL, Docker, minikube, home LAN) found no overlap with `10.x` ranges. Re-run it if your local networks change.

## Prerequisites

```bash
# Azure CLI extensions (Bastion tunnel for AKS lives in aks-preview)
az extension add -n aks-preview && az extension add -n bastion

# Resource providers. The azurerm provider is configured with
# resource_provider_registrations = "none", so register explicitly:
az provider register -n Microsoft.ContainerRegistry   # NotRegistered on 2026-11-30
az provider show -n Microsoft.ContainerRegistry --query registrationState -o tsv   # wait for Registered

# Preview feature for disabling kube-proxy (still Registered since Phase 1)
az feature show --namespace Microsoft.ContainerService --name KubeProxyConfigurationPreview --query properties.state -o tsv

# Quota and SKU: re-check before changing sizes (ADR 0006)
az vm list-usage -l swedencentral -o table | grep -E 'Total Regional vCPUs|Dasv7'
```

Tools: `az`, `terraform` ~1.15, `kubectl`, `kubelogin`, `helm`, `cilium` and `hubble` CLIs (installed in Phase 1).

## Deploy `infra/` (only after reviewing the plan)

```bash
cd terraform/environments/platform/infra
cp terraform.tfvars.example terraform.tfvars    # fill in subscription_id; keep enable_bastion = true for the first run
terraform init                                  # remote backend, key environments/platform-infra.tfstate
terraform fmt -check -recursive ../../../modules ../ && terraform validate
terraform plan -out=tfplan                      # review: nothing in rg-tfstate-neu; azapi type ends in -preview
terraform apply tfplan
```

**Right after the apply**, the nodes are **NotReady** (there's no CNI yet), and AKS auto-repair starts rebooting, reimaging and redeploying them after about 5 minutes. Run the access checks below and continue with the bootstrap root promptly.

## Private API access through Bastion

```bash
RG=$(terraform output -raw resource_group_name); AKS=$(terraform output -raw cluster_name)
KCFG=~/.kube/platform.kubeconfig                     # dedicated file: the tunnel command edits it in place

az aks get-credentials -g "$RG" -n "$AKS" --file "$KCFG"     # no --admin: local accounts are disabled
kubelogin convert-kubeconfig -l azurecli --kubeconfig "$KCFG"
eval "$(terraform output -raw bastion_tunnel_command)"         # opens a subshell; exit or Ctrl-D closes the tunnel
```

`az aks bastion tunnel` runs `az network bastion tunnel --target-resource-id <cluster> --resource-port 443` in the background. It rewrites the kubeconfig's `server` to `https://localhost:8443/` and sets `tls-server-name` to the private FQDN, so the cluster CA and the hostname are still verified. Never add `insecure-skip-tls-verify`.

Reading failures: tunnel errors mean Bastion is missing or the extension isn't installed; x509 means a wrong `tls-server-name`; 401 is a token or `az login` problem; 403 is a missing role or not-yet-propagated RBAC.

### Verify on the real cluster (not from apply output)

```bash
kubectl get --raw='/readyz?verbose'                           # tunnel + TLS + Entra token + RBAC
kubectl get nodes -o wide                                     # NotReady until Cilium is installed (expected)
kubectl -n kube-system get ds kube-proxy                      # must be NotFound
az aks show -g "$RG" -n "$AKS" --query "{fqdn:fqdn, privateFqdn:privateFqdn, oidc:oidcIssuerProfile.issuerUrl}" -o json
#   fqdn should be null (no public FQDN)
terraform output kube_proxy_config_readback                   # informational only; in Phase 1 it read {} after a successful disable
```

After any later change to the cluster made through azurerm (stable API), check again that `ds/kube-proxy` is still absent.

## DNS delegation

Terraform creates the zone and outputs its four name servers:

```bash
terraform output dns_name_servers
```

At the registrar (Spaceship), replace the default name servers with these four. It's safe to do right after the zone exists: nothing is served for the domain yet, and delegating early leaves time for propagation before cert-manager's DNS-01 challenges need it. Verify:

```bash
dig NS my-azure-shop.co +short                 # the four Azure name servers
dig NS my-azure-shop.co +trace | tail -20      # the .co servers delegate to Azure
```

If the zone is ever destroyed and recreated, Azure may assign different name servers; update the registrar again.

## Day 0: bootstrap (Cilium → Argo CD → root Application)

Right after the infra apply, inside the Bastion tunnel subshell:

```bash
FQDN=$(terraform -chdir=terraform/environments/platform/infra output -raw aks_private_fqdn)
sed -i "s|^k8sServiceHost: .*|k8sServiceHost: \"$FQDN\"|" argocd/values/cilium/values-env.yaml
# commit and push it: Argo CD reads values from GitHub main, Terraform reads the local file
cd terraform/environments/platform/bootstrap
terraform init && terraform plan -out=tfplan      # expect 3 to add; the precondition rejects a placeholder FQDN
terraform apply tfplan
```

On Day 0, `main.tf` (now kept at tag `platform-day0`) installed `cilium/cilium` 1.20.5 and `argo/argo-cd` 10.20.0 with the values files under [`argocd/values/`](../../../argocd/values/), then applied [`argocd/apps/root.yaml`](../../../argocd/apps/root.yaml) unchanged. After the handover the root holds only [`removed.tf`](bootstrap/removed.tf). The handover to Argo CD is described in [`argocd/`](../../../argocd/README.md) and [ADR 0005](../../../docs/decisions/0005-terraform-bootstrap-argocd-self-management.md). Before it, tag the Day-0 revision (`git tag platform-day0`): that revision is what recovery re-applies on a new cluster.

## Daily operations

| Goal | How | Still billed |
|---|---|---|
| Remove Bastion when not working | `enable_bastion = false`, plan (expect **only** `module.bastion[0].*` destroyed), apply | Nothing for Bastion |
| Bring it back | `enable_bastion = true`, plan, apply (several minutes) | |
| Pause the cluster | `az aks stop -g rg-platform-sdc -n aks-platform-sdc` / `az aks start …` | OS disks, load balancer and its public IP |
| End of the project | `terraform destroy` in `infra/` (the bootstrap root is already empty), then `az resource list` to check for leftovers. Never touch `bootstrap/state-storage` | Nothing |

`az aks stop` changes power state outside Terraform. That's expected, and Terraform doesn't track it.

## Managed data services: one-time database setup

Terraform creates the PostgreSQL server and the empty `astronomy_db`. ASO creates the services' identities. The Entra roles for those identities, the schema and the product data are SQL with no ARM equivalent, so they're one operator step: [`app/postgres/astronomy-db-entra.sql`](../../../app/postgres/astronomy-db-entra.sql), run once as the server's Entra administrator.

The server has no public endpoint, so `psql` runs in a short-lived pod in the cluster. The admin token goes in on stdin, never into the pod spec:

```bash
NS=astronomy-shop
CATALOG_OID=$(kubectl -n $NS get cm product-catalog-identity -o jsonpath='{.data.principalId}')
ACCOUNTING_OID=$(kubectl -n $NS get cm accounting-identity -o jsonpath='{.data.principalId}')
PGHOST=$(terraform -chdir=terraform/environments/platform/infra output -raw postgres_fqdn)
ADMIN=$(az ad signed-in-user show --query userPrincipalName -o tsv)
{ az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv
  cat app/postgres/astronomy-db-entra.sql; } |
kubectl -n $NS run pg-setup --rm -i --restart=Never --image=docker.io/library/postgres:17-alpine -- \
  sh -c "read -r PGPASSWORD; export PGPASSWORD; psql 'host=$PGHOST dbname=postgres user=$ADMIN sslmode=require' \
         -v ON_ERROR_STOP=1 -v catalog_oid=$CATALOG_OID -v accounting_oid=$ACCOUNTING_OID -f -"
```

## Drift detection

[`.github/workflows/terraform-drift.yml`](../../../.github/workflows/terraform-drift.yml) runs a read-only `terraform plan -detailed-exitcode -lock=false` against this root on weekday mornings and reports drift in a GitHub issue labelled `drift`. It is **documented but inactive**: every job is skipped until the repository variable `DRIFT_DETECTION_ENABLED` is `true`, and it has never run.

To enable it after a redeploy:

1. **Plan-only identity** (a Terraform-owned bootstrap identity, not written yet):
   - A federated credential for `main` of this repository. GitHub presents this repository's ID-based subject (`repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`); check with `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`.
   - **Reader** on the subscription or the platform resource groups, and **Storage Blob Data Reader** on the `tfstate` container. `-lock=false` means it never needs to write the state lease.
   - **Unverified:** reading the AKS cluster may also need `listClusterUserCredential` (*Azure Kubernetes Service Cluster User Role* on the cluster). Confirm with the first run.
2. **Repository variables:** the same inputs as `terraform.tfvars` (names in the workflow header). `TF_OPERATOR_OBJECT_ID` is required: without it, `operator_object_id` falls back to the identity running Terraform, and every operator role assignment shows as drift.
3. **Repository secret** `TF_POSTGRES_ENTRA_ADMIN_UPN` when PostgreSQL is enabled.
4. Set `DRIFT_DETECTION_ENABLED` to `true`, then run it once by hand (`workflow_dispatch`).

Drift is resolved by a person: revert the out-of-band change, or change the code and apply a reviewed plan. In-cluster drift isn't checked here: Argo CD shows it as OutOfSync.

## Cost (Retail Prices API, swedencentral, 2026-11-29)

| Item | Price | Billed when |
|---|---|---|
| 2 × `D4as_v7` nodes | $0.194/h each | Running |
| Node OS disks, 2 × 64 GB managed | ~$0.015/h each (Phase 1 figure for P6) | Until destroyed |
| **Bastion Standard** | **$0.29/h** | **While it exists**; it can't be stopped |
| Standard public IPs (AKS egress, Bastion) | $0.005/h each | While allocated |
| Standard Load Balancer (AKS) | not retrieved; check the pricing page | Always |
| ACR Basic | $0.1666/day | Always |
| Azure DNS zone | not retrieved (about $0.50 per zone per month) | Always |

That comes to about **$0.71/h while working** (≈$17/day) and about **$0.05/h overnight** with the cluster stopped and Bastion removed, excluding the load balancer and DNS. The managed data services add to the always-on cost: Managed Redis `Balanced_B0` about $0.017/h, PostgreSQL about $0.19/h on `GP_Standard_D2ds_v5` (B1ms would be about $0.02/h) plus storage (compute can be stopped), Event Hubs Standard 1 TU about $0.03/h, plus private endpoints and private DNS zones. Each can be removed with its `enable_*` toggle. Budget alert: `lab-monthly-100usd`.

## Limitations and support boundary

- **BYOCNI:** Microsoft doesn't support CNI-related issues; Cilium is self-supported.
- **Preview dependencies:** `KubeProxyConfigurationPreview`, and Bastion connectivity for AKS (labelled preview on the AKS docs page; the CLI command ships in `aks-preview`).
- **Upgrades:** a surge node doesn't fit the 10-vCPU quota, and `maxUnavailable` isn't allowed on system pools. Upgrades are manual and need a quota increase first.
- **Bastion's public endpoint** accepts 443 from the internet by design; access is controlled by Entra ID sign-in and Azure RBAC.
