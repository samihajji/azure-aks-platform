# CLAUDE.md: project guide

This file is the authoritative guide for working in this repository. Where it conflicts with older notes, this file wins.

## 1. What the project is

**Azure Cloud-Native Platform on AKS** is a portfolio and learning project. It explores Cilium and eBPF networking, Terraform, GitOps with Argo CD, Microsoft Entra Workload ID, managed Azure data services and OpenTelemetry.

- Workload region: **Sweden Central (`swedencentral`)**. Terraform state stays in **North Europe** (`rg-tfstate-neu` / `sttfstateneu001lab`); don't move it. Why: West Europe rejects new tenants, and North Europe offered this subscription no general-purpose VM sizes. See `docs/architecture/README.md`.
- Subscription: **Pay-As-You-Go** (upgraded from Free Trial; credit until 2026-12-09). Regional quota is 10 vCPU and family quotas vary. Check `az vm list-usage` and `az vm list-skus` before choosing any size. Budget alert: `lab-monthly-100usd`.
- It's a cost-conscious lab, not a production platform.
- **Story of the repo:** Phase 1 (the Cilium sandbox, conceptually "phase 0") was built to understand upstream Cilium/eBPF on AKS BYOCNI. Phase 2 (the platform) builds a full platform on that same upstream Cilium foundation: understand the technology first, then build around it. Both live in this repo on purpose: the sandbox shows depth, the platform shows breadth, and the platform reuses the sandbox's foundation (state backend, Terraform conventions, Cilium values and lessons, policy manifests).
- **Status:** Phase 1 is complete and was destroyed on 2026-11-17. Phase 2's plan was approved on 2026-11-29 (ADRs 0001–0006 in `docs/decisions/`). On 2026-12-04 the platform cluster was deployed (`platform/infra`), bootstrapped, and handed over to Argo CD (the `platform/bootstrap` state is empty). The same day, the add-ons (Gateway API, cert-manager, ASO, ExternalDNS) and the Astronomy Shop went live, with Managed Redis, PostgreSQL and Event Hubs on Entra-only auth. **The whole Azure environment was then destroyed that night** (state backend kept); `docs/platform/README.md` explains the build and how to bring it back. Next: network policies, ADRs for ASO, data services and routing, and the plan-only Terraform workflow. See `README.md` → Roadmap.
- **Handoff notes** for a fresh session: `memory/HANDOFF-cilium-sandbox-to-platform.md` (local, git-ignored).
- Local-only learning notes (`docs/cilium/*.md` except the README, `docs/cilium/evidence/`, `docs/architecture/*.md` except the README, `docs/platform/*.md` except the README, `docs/platform/evidence/`) are git-ignored on purpose. Don't commit them. The Phase 2 journal is `docs/platform/platform-lab-runthrough.md` (local): append to it at every step.

## 2. Scope

**In scope:**

- A single AKS cluster at a time, in two phases (§3).
- Terraform-managed Azure infrastructure with remote state.
- Argo CD installed by Terraform, then self-managed through GitOps.
- Azure Bastion (native-client tunneling) as the only path to the private API.
- Gateway API served by **Cilium's Gateway API implementation** (not Application Gateway for Containers, which can't reach pods on BYOCNI; ADR 0004), cert-manager, ExternalDNS with Azure DNS.
- Managed Azure data services as the workload needs them: Azure Managed Redis and PostgreSQL Flexible Server first, Event Hubs (Kafka endpoint) as a stretch goal.
- Microsoft Entra Workload ID, with **Azure Service Operator (ASO)** managing workload identities, federated credentials and role assignments from Git (owner decision, 2026-11-29).
- Azure Container Registry and GitHub Actions with OIDC (image builds; a scheduled, plan-only drift-detection workflow, documented and inactive).
- The workload: the **OpenTelemetry Astronomy Shop** (§6, ADR 0001).
- Upstream Cilium: network policies, WireGuard transparent encryption, Hubble. Service meshes (Cilium ztunnel, Cilium mutual auth, Istio Ambient) are documented as alternatives only, not deployed.

**Out of scope:**

- **CAPZ and a separate management cluster.** (ASO was out of scope too, until the owner brought it back for identity management on 2026-11-29.)
- Application Gateway for Containers and the ALB Controller (ADR 0004), and ACNS (ADR 0002).
- Multiple environments, multiple regions, multiple tenants or subscriptions.

Don't reintroduce out-of-scope items, even if older notes mention them, unless the owner explicitly revisits that decision.

## 3. The two phases are separate clusters

| | Phase 1: Cilium sandbox | Phase 2: platform cluster |
|---|---|---|
| Purpose | Learn Cilium/eBPF internals | Run the platform and workload |
| AKS networking | BYOCNI (`--network-plugin none`) | BYOCNI (`--network-plugin none`), ADR 0002 |
| Who manages Cilium | The owner, with Helm (upstream 1.20.4) | The owner: Terraform on Day 0, then Argo CD (upstream 1.20.5) |
| Hubble | Upstream Hubble, configured through Cilium itself | Same; no ACNS |
| Private API access | SSH jumpbox (admin `/32`) | Azure Bastion native-client tunnel (ADR 0003) |
| Lifetime | Disposable: destroyed once findings are documented in `docs/cilium/` | Long-lived for the duration of the project |
| Terraform | `terraform/environments/cilium-sandbox/` | `terraform/environments/platform/{infra,bootstrap}/` (ADR 0005) |

- Nothing runs on both clusters; only code, values, conventions and lessons carry over.
- A sandbox finding still has to be re-verified on the platform cluster (new Cilium patch, new node image, WireGuard on top of VXLAN, Gateway API).
- Both clusters' kube-proxy replacement depends on a **preview** AKS feature (`KubeProxyConfigurationPreview`) and a `-preview` API version. See `terraform/modules/aks-byocni/main.tf`.

## 4. Ownership: Terraform vs Argo CD

- **Terraform `platform/infra` owns Azure resources**:
  - resource groups, networking, AKS, Bastion, ACR
  - managed data services, DNS zones
  - the **bootstrap identities** only: the ASO controller identity, the kubelet's AcrPull, and, once written, the plan-only CI identity
  - remote state
- **Terraform `platform/bootstrap` owns the Day-0 install** (Cilium, Argo CD, the root Application) and gives it up with `removed { destroy = false }` once Argo CD has adopted it (ADR 0005).
- **Argo CD owns in-cluster state** after the handover, including itself, Cilium, add-ons, ASO custom resources and the application.
- **ASO owns workload identities** (user-assigned identities, federated credentials, role assignments, the Redis access-policy assignment) from custom resources in Git. Terraform-owned Azure resources appear in ASO only as read-only mirrors (`serviceoperator.azure.com/reconcile-policy: skip`).
- After the handover, Terraform must not keep managing what Argo CD manages, and Terraform and ASO never manage the same Azure resource.

## 5. Decision status

- Approved decisions and open questions are tracked in `docs/architecture/README.md`. ADRs go in `docs/decisions/`.
- Treat anything not listed as approved as a proposal that needs research and the owner's review.

## 6. The workload: OpenTelemetry Astronomy Shop

- **Chosen** (ADR 0001): release **3.1.0**, deployed with the community chart `opentelemetry-demo` **0.42.8** and our own values. The source is imported into `app/astronomy-shop/` from the upstream tag with `git subtree --squash`. Not deployed: the AI stack (agent, chatbot, MCP) and fraud-detection (owner decision, 2026-12-04).
- Run a **trimmed** component set (no AI stack, no OpenSearch). Memory, not vCPU, is the constraint on 2 × 16 GiB nodes (ADR 0006).
- Only modified services are rebuilt into ACR; all others use the upstream `3.1.0-<service>` images.
- **For any third-party application:**
  - analyse it **from its source code** at a pinned commit, never from assumptions
  - preserve its LICENSE, copyright and attribution notices
  - never edit its own agent or instruction files (`CLAUDE.md`, `AGENTS.md`)
  - inspect tracked `.env` files, sanitise credentials, keep example templates, and run Gitleaks before importing
- **Dependency replacements** (in-cluster → managed services, passwords → Entra) must be guided by the service's actual code and tests, and only where the specific language, SDK and driver support them.

## 7. Engineering principles

- **Least privilege:** narrowly scoped identities and role assignments; no shared credentials.
- **Cost awareness:** pick lab-appropriate SKUs, destroy idle environments, and state the cost implications of a proposal.
- **Reproducibility:** everything is defined in code or documented as a repeatable procedure.
- **Incremental implementation:** make small, reviewable changes, each with a clear purpose.
- **Documentation and evidence:** findings record the commands, outputs and versions that support them. Never claim results, benchmarks or improvements that weren't measured.

## 8. Working rules

- **Inspect before proposing.**
  - Read the existing code and docs in this repo first.
  - Check official documentation: Microsoft Learn (use the Microsoft Learn MCP tools) for Azure, the Cilium docs for Cilium, and upstream docs for other tools.
- **Don't invent.**
  - No made-up service dependencies, configuration variables, Azure SDK or driver support, Azure feature availability, or Cilium capabilities.
  - If something isn't in the code or docs, write **"not found"**. Mark unverified claims as such.
- **Distinguish** what is implemented, approved, proposed and still under research.
- **Stop and ask for review before:**
  - any infrastructure change (`terraform apply`/`destroy`, `az`/`kubectl`/`helm` commands that mutate state)
  - Git commits or pushes, or changes to remotes
  - substantial architectural choices, or adding a new component or dependency
- **Never commit** secrets, `.env` files with real values, Terraform state, `*.tfvars` with real values, kubeconfigs, certificates or private keys. Use `git add` with explicit paths, never `git add .`, and run Gitleaks before pushing.
- **Ingress** uses Gateway API (Gateway + HTTPRoutes), not `Ingress`. TLS terminates at the Gateway.
- **Docs** are Markdown and live under `docs/`.

## 9. Where to look

| Path | Contents |
|---|---|
| `README.md` | Project overview, intended architecture, roadmap |
| `docs/architecture/` | Decision status (approved vs open) |
| `docs/decisions/` | Architecture decision records (0001–0006 so far) |
| `docs/cilium/` | Phase 1 summary, Cilium Helm values, test manifests |
| `docs/diagrams/` | Overview diagrams (PNG) used by the READMEs |
| `terraform/` | Terraform layout and environment scopes |
| `terraform/environments/platform/` | Phase 2: `infra/` (Azure) and `bootstrap/` (Day-0 install, handed over to Argo CD; tag `platform-day0`), with the runbook |
| `terraform/modules/` | `aks-byocni`, `bastion` (Phase 2); `jumpbox` (Phase 1 history) |
| `argocd/` | GitOps layout, values files consumed by both Terraform and Argo CD, handover model |
| `app/` | Application source (the Astronomy Shop, once imported) |

## 10. Working patterns (proven in Phase 1)

- **Owner-driven hands-on, Claude-driven verification.**
  - The owner runs mutating steps (`terraform apply`/`destroy`, `helm`, `kubectl` changes) and sends short reports with commands and outputs.
  - Claude checks every claim against official docs, corrects mistakes explicitly, and updates the docs in the same turn.
  - Read-only checks (`az … list/show`, `kubectl get`, `cilium-dbg` reads) are fine without asking.
- **Keep docs current continuously,** not at the end. After each report: write it up, update the status, index and roadmap in the relevant README, and run Gitleaks on `docs/`.
- **Write-up format:**
  - five headings: *Objective / Setup and commands / What I observed / What I learned / Questions and remaining uncertainties*
  - raw outputs in `evidence/` files, each with a header (command, node, time, verbatim or trimmed)
  - corrections kept visible
  - inferences marked **unverified**, with a test that would close them
  - no performance claims without measurements
- **Local vs published.**
  - Personal learning write-ups, raw evidence and architecture notes stay **local and git-ignored** (`docs/cilium/*.md` except the README, `docs/cilium/evidence/`, `docs/architecture/*.md` except the README).
  - Published: self-contained READMEs written for visitors, code, values, manifests and diagrams. A README must never link to an unpublished file.
- **READMEs for skimmers.** Most visitors read only the root README: lead with the diagrams, the key findings and the story, and fold details into `<details>`.
- **Git.**
  - Conventional Commits (`type(scope): subject` plus a body explaining why), with commits ordered so no commit links to a file that doesn't exist yet.
  - Explicit `git add <paths>`.
  - `gitleaks git --pre-commit --staged` before every commit, and a full-history scan before a push.
  - GitHub no-reply author email, **no AI-attribution trailers**.
  - Commit and push only when asked.
- **Terraform.**
  - Save a plan, review it, apply exactly that plan.
  - Verify the result on the real system, not from apply output or ARM readback.
  - Use `azapi` only for azurerm gaps, after checking that the property exists in the chosen API version (preview-only properties are silently dropped by stable versions).
  - After a destroy, inventory the subscription (`az resource list`, role assignments).
- **Helm.** `helm upgrade -f <values>` without `--reuse-values`: the values file is the single source of truth. Audit chart defaults with `helm show values`.
- **Diagrams.**
  - draw.io XML generated by scripts (local copies in `memory/tools/drawio-generators/`), rendered to PNG and visually checked before delivery.
  - Detailed versions are for study; compact 1200×700 versions are for LinkedIn (PNG at 2×).
  - Official logos are embedded, with a credit line.
- **Cost hygiene.** Stop clusters when idle, remove Bastion when not working (`enable_bastion = false`; it bills hourly and can't be stopped), destroy disposable environments when finished, and keep the budget alert.

