# ADR 0005: A second environment on AKS, and monitoring there

- **Status:** Accepted
- **Date:** 2026-12-21

## Context

The kind cluster runs inside one VM on a laptop (4 physical cores, 6 virtual CPUs for the VM). Every node, including the control plane, shares those CPUs, and nothing is reserved for the control plane. Adding the monitoring stack pushed the VM past its limit three times in one day. Starved health checks and leader-election renewals restarted the controller manager and scheduler, and each restart re-read the cluster and added load. One collapse came with no change applied. In normal running the CPU pressure was about 9%; the failures came from bursts with no isolation, not from average load.

A bigger laptop would make collapses rarer but would not isolate the control plane. In regulated companies, developer laptops and virtual desktops often can't run nested virtualization at all, so local clusters aren't where realistic environments live anyway.

## Decision

1. **Add an environment, `aks`, next to `kind`, in the same repository and the same GitOps setup.** An environment is three folders: `clusters/<env>/` (how the cluster is made, plus its root Application), `apps/<env>/` (the pinned Applications) and `environments/<env>/` (the services' values). `bootstrap/`, `platform/`, `monitoring/` and `smoke/` are shared. Version pins are copied per environment on purpose: promotion is a reviewed pull request per environment. ApplicationSets are left for when there are more clusters.
2. **Terraform creates the AKS cluster** (`clusters/aks/terraform/`), with state in Azure Storage using Entra ID auth only (no account keys), versioning and soft delete. It's applied from the operator's machine. CI runs `fmt`, `validate`, TFLint and Trivy, and a plan/apply pipeline with an OIDC identity is out of scope.
3. **The cluster follows the managed-Kubernetes baseline where the lab can afford it:**
   - **Access:** Entra ID sign-in with Azure RBAC, local accounts disabled (no static admin credential), and the API server limited to authorized IP ranges kept out of Git. Run-command is disabled.
   - **Network:** Azure CNI overlay with Cilium, which enforces the same NetworkPolicies as kind.
   - **Upgrades:** automatic patch upgrades and weekly node-image updates, each in a Saturday window.
   - **Nodes:** 3 × D2s_v4 across zones, Azure Linux, surge 1, which fits a 10-vCPU quota during upgrades.
   - **Cost:** Free tier control plane; nothing public (no LoadBalancer services; access by port-forward through the authenticated API server); `make aks-stop` between sessions.
4. **Same bootstrap for both clusters.** `scripts/cluster-prepare.sh` (namespace and sealing key) and `scripts/argocd-up.sh <env>` run for both. The lab's one sealing key and read-only deploy key are reused (ADR 0004); a key per environment is the regulated practice.
5. **The monitoring stack runs on AKS only.** It is the self-hosted kube-prometheus-stack, portable to EKS; managed Prometheus and Grafana (Azure Monitor ↔ Amazon Managed Service for Prometheus and Managed Grafana) is the alternative most companies would weigh. On AKS:
   - **Alerts as code:** six symptom- and cause-based alerts, unit-tested with promtool in CI, each with a runbook entry.
   - **Dashboard as code:** read-only in Grafana.
   - **Automated canary analysis** for the web tier: the platform's `canary-health` AnalysisTemplate judges the canary's own pods.

## Consequences

- **kind is the fast, free loop** for the delivery path; **AKS is where the realistic checks run** (monitoring, canary analysis, Entra ID access, managed upgrades). Environment-specific settings show up as small diffs between `apps/kind/` and `apps/aks/`.
- **Running costs money:** about $0.35/hour with the nodes running, near zero stopped. The subscription's budget alert is the backstop.
- **Two Trivy findings are accepted with reasons** (`.trivyignore`): no Azure Monitor logs, and a public API server limited by IP ranges instead of a private cluster.
- **A project permission and a change that needs it should be merged separately.** Child Applications sync on their own schedule, so the sync waves don't order them (drills, round 4).
