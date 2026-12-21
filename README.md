# shopstack-gitops

[![ci](https://github.com/gopal-devops-labs/shopstack-gitops/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/gopal-devops-labs/shopstack-gitops/actions/workflows/ci.yml?query=branch%3Amain)

The platform team's environment repository for ShopStack, a small three-tier store (web → API → PostgreSQL) used as the workload for DevOps, DevSecOps and platform-engineering labs. It holds what the service teams don't: the cluster, the guardrails every namespace gets, the platform's database, and which **published, signed** version of each service runs in each environment. Its history is the deployment history.

> **About this project:** a personal lab project by Gopal Sudarsanam, built with AI pair-programming (Claude Code). I made the architecture and platform decisions, and I review, test and run every change myself.

It runs two environments: **kind**, a 3-node cluster on a laptop for the fast local loop, and **aks**, an Azure Kubernetes Service cluster created by **Terraform**, where monitoring, alerts and automated canary analysis run. **Argo CD, inside each cluster, deploys everything from this repo:** a merged pull request is the only way to change what runs. No pipeline or laptop holds deployment credentials, rollback is `git revert`, and manual changes in the cluster are undone automatically. Secrets are in Git too, **encrypted** (Sealed Secrets). **Admission policies** (Kyverno) refuse any image in the namespace that isn't ours and signed by the shared pipeline. The web tier is released as a **canary** with Argo Rollouts; on AKS, a Prometheus analysis of the canary's own pods promotes or aborts it.

## What runs where

```text
kind cluster "shopstack" (Kubernetes v1.37.0)
├── control-plane          metrics-server
├── worker                 ┐ app pods spread across both workers
└── worker2                ┘ (one replica per node, per revision)

namespace argocd          Argo CD: watches this repo's main branch (read-only deploy key)
namespace argo-rollouts   Argo Rollouts controller (canary releases)
namespace sealed-secrets  Sealed Secrets controller (decrypts the SealedSecrets in platform/secrets/)
namespace kyverno         Kyverno: admission controller (3 replicas) and reports controller

namespace shopstack (Pod Security: restricted, default-deny network, admission policies)
├── shopstack-web   4–6 pods   Rollout (canary), chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-web
│                              + smoke-gate Job after every sync (read-only end-to-end checks)
├── shopstack-api   2–4 pods   chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-api
│                              + migration Job before every sync, seed Job after
└── postgres-0      StatefulSet, 1 Gi volume (the platform's database, not a service's)
```

**On AKS** the same layout runs on 3 managed nodes (`Standard_D2s_v4`, one per zone), plus `namespace monitoring`: Prometheus Operator, Prometheus, Alertmanager, Grafana, kube-state-metrics and an in-cluster alert receiver.

Argo CD applies `apps/<env>/` in waves: the AppProjects, then the Sealed Secrets and Kyverno controllers (and, on AKS, the monitoring stack), then the platform pieces (admission policies first, ready before anything else starts) and the Rollouts controller, then the API (its migration runs before any new pod), then web.

Allowed traffic, everything else blocked: anyone → web :8080 → API :8000 → PostgreSQL :5432, plus DNS.

## Run it

| Tool | Version used | Notes |
| --- | --- | --- |
| Docker | Colima, 6 CPUs, 8 GiB | kind only. The running environment uses about 4 GiB |
| kind | v0.33.0 | The node image is pinned by digest in [`clusters/kind/cluster.yaml`](clusters/kind/cluster.yaml) |
| kubectl | v1.37 | Within one minor version of the cluster |
| Helm | v4.3 | Installs Argo CD; Argo CD renders the service charts itself |
| argocd CLI, kubectl-argo-rollouts | v3.6.6, v1.11.0 | Optional: status, promote and abort from the terminal |
| cosign | v3.1 | `make verify` |
| kubeseal | v0.41.2 | Only to seal or rotate a secret (`make seal-secrets`, `make rotate-admin-key`) |
| Python | 3.12+ | The smoke test (standard library only) |
| Azure CLI, Terraform, kubelogin | 2.x, v1.17, v0.2.23 | AKS only. kubelogin gives kubectl an Entra ID token from the Azure CLI |

```bash
make sealing-key    # once per laptop: the Sealed Secrets key pair (private key stays in ~/.config/shopstack)
make kind-up        # cluster, metrics-server, the namespace and the sealing key
make argocd-up      # Argo CD, the repository credential, the projects and the root Application
make kind-test      # end-to-end smoke test through port-forwards: 14 checks, places a test order (= make e2e-test ENV=kind)
make argocd-ui      # Argo CD UI on http://localhost:8081
make kind-status    # nodes, pods, HPAs, PDBs
make kind-down      # delete the cluster (database and Secrets included)
```

`make argocd-up` needs the private half of this repo's read-only deploy key in `~/.ssh/shopstack-gitops-argocd` (or `ARGOCD_REPO_KEY`); it goes straight into a cluster Secret.

`make kind-up` needs the Sealed Secrets private key that matches [`bootstrap/sealed-secrets/cert.pem`](bootstrap/sealed-secrets/cert.pem). On a new laptop, either restore it into `~/.config/shopstack/` from where it's backed up, or create a new pair with `make sealing-key` and re-seal the secrets with `make seal-secrets NEW_ENVIRONMENT=1` (a pull request; the new cluster starts with an empty database).

Open the store: `kubectl -n shopstack port-forward svc/shopstack-web 8080:8080`, then <http://localhost:8080>.

### The AKS environment

Needs an Azure subscription with about 8 vCPUs of `DSv4` quota in `centralus`, and the same two keys as kind (the deploy key and the sealing key).

```bash
az login
make aks-state                   # once: Terraform state storage; writes clusters/aks/terraform/backend.hcl (git-ignored)
cp clusters/aks/terraform/personal.auto.tfvars.example clusters/aks/terraform/personal.auto.tfvars
                                 # then set your public address: only it may reach the API server
make aks-up                      # Terraform (shows the plan, asks), Entra ID kubeconfig, sealing key, Argo CD
make e2e-test ENV=aks            # the same 14 checks
make grafana-ui                  # "ShopStack service health" dashboard; also prometheus-ui, argocd-ui
make aks-stop                    # after every session: stops the nodes (aks-start to resume)
make aks-down                    # destroy everything Terraform created
```

**Cost:** about $0.35 an hour while running (3 nodes, disks, the outbound load balancer), close to nothing while stopped. If your public address changes, kubectl gets refused: update `personal.auto.tfvars` and run `make aks-up` again.

### Change what runs

Every change is a pull request to `main`; Argo CD applies it after the merge. The `main` ruleset requires a pull request, all seven CI checks passing (manifests, pinned signatures and digests for each environment, alert-rule tests, Terraform, the smoke-test lint, hygiene) on a branch that is up to date with `main`, and no force-push or deletion. CodeQL scans the workflows and the smoke test.

| To | Change |
| --- | --- |
| Deploy a new chart version | `targetRevision` in `apps/<env>/<service>.yaml`, one pull request per environment (kind first) |
| Change a setting | `environments/<env>/<service>.values.yaml` |
| Roll back | `git revert` the change. A web rollback to an older version skips the canary steps |
| Promote or abort a web canary | kind: `kubectl argo rollouts promote shopstack-web -n shopstack` (or `abort`), or the Argo CD UI. AKS: the analysis decides; a person promotes only when it's inconclusive |
| Change what a group of Applications may deploy | `bootstrap/projects.yaml` (the AppProjects; Argo CD applies them) |
| Rotate the API admin key | `make rotate-admin-key`, commit through a pull request; after the sync, `kubectl -n shopstack rollout restart deployment shopstack-api` (the API reads the key at startup) |
| Stop changes during an incident (break-glass) | Turn off auto-sync for the Application in Argo CD, fix, then turn it back on |

## Supply-chain controls

- **Pinned versions.** Each Application pins its chart version; each chart pins its image by `appVersion`; there is no `latest`. Promotion and rollback are reviewed one-line changes.
- **Signatures and digests checked before merge.** `make verify` (and CI on every pull request) checks each of our charts and images with cosign against the only trusted signing identity: a released version (`vN` tag) of the shared CI workflows (`gopal-devops-labs/shopstack-ci`), and for images, called by the service's `release` workflow. Upstream charts that aren't signed (Argo CD, Argo Rollouts, Sealed Secrets, Kyverno, kube-prometheus-stack) are pinned by digest and checked against it; the Sealed Secrets, Kyverno, Prometheus Operator and kube-state-metrics images are pinned by digest and checked against their projects' own signatures. Each environment's pins are checked (`make verify ENV=kind|aks`).
- **Signatures enforced in the cluster.** Two Kyverno policies in [`platform/policies/`](platform/policies/), `Enforce` and fail closed:
  - `signed-images`: every image of ours, in containers and init containers, needs the same signature `make verify` checks, from a release build (the service's `release` workflow), so main-branch builds are refused.
  - `image-sources`: only our registry, or the official PostgreSQL image pinned by digest; a version tag or digest is required, and `latest` is refused.

  A refused release fails the Argo CD sync with the policy's message (see Troubleshooting). If Kyverno is down, new pods in `shopstack` are refused and running pods keep serving. Policy reports (`kubectl get policyreport -n shopstack`) show pass or fail per pod and controller.
- **Secrets in Git, encrypted.** SealedSecrets (strict scope: each decrypts only under its own name and namespace) go through pull requests like everything else. The sealing private key never enters Git: it lives in `~/.config/shopstack/` and the cluster.
- **Least privilege for Argo CD.** It reads this repo with a read-only deploy key. AppProjects, themselves kept in sync by Argo CD, limit what each group of Applications may deploy: the service projects can use only their charts and this repo, only the `shopstack` namespace, and can't create Secrets, SealedSecrets, admission policies, Roles or anything cluster-wide. The built-in `default` project is locked.
- **Checked in CI.** Every pull request runs a secret scan of the full history, workflow lint, ShellCheck, schema validation of every manifest including the Argo CD, Rollouts and Prometheus Operator resources (kubeconform), a Trivy misconfiguration gate over the manifests and the Terraform, Terraform `fmt`, `validate` and TFLint, the alert rules' unit tests (promtool), the signature checks for both environments, and lint of the smoke test.

## Monitoring, alerts and canary analysis (AKS)

| Piece | File | What it does |
| --- | --- | --- |
| Monitoring stack | [`apps/aks/monitoring.yaml`](apps/aks/monitoring.yaml) | kube-prometheus-stack, one replica each, images pinned by digest, Grafana admin password sealed, no anonymous access, no plugin downloads at startup |
| Scraping | the services' charts (ServiceMonitor), [`platform/networkpolicy-monitoring.yaml`](platform/networkpolicy-monitoring.yaml) | Every API and web pod every 30 s; web series carry their canary revision. Only Prometheus may reach the metrics ports |
| Alerts | [`monitoring/rules.yaml`](monitoring/rules.yaml), tests in [`tests/alerts/`](tests/alerts/) | Six alerts: error ratio, p95 latency, web → API failures (page); target down, restarts, canary aborted (ticket). Unit-tested in CI with promtool. Alertmanager sends them to an in-cluster receiver that logs them (stand-in for PagerDuty, Opsgenie or Teams) |
| Runbooks | [`docs/runbooks.md`](docs/runbooks.md) | One entry per alert, linked from the alert |
| Dashboard | [`monitoring/dashboards/`](monitoring/dashboards/) | "ShopStack service health": traffic, errors and latency per service, web → API calls, each canary revision on its own, orders, pods. Read-only in Grafana: change it through a pull request |
| Canary analysis | [`platform/analysis-canary-health.yaml`](platform/analysis-canary-health.yaml) | After the first canary step: the canary pods' 5xx ratio (at most 1%) and p95 (at most 0.5 s), three measurements. Pass continues, fail aborts, fewer than 30 requests pauses for a person, a Prometheus failure never passes |

## The platform pieces

The service charts assume these exist. Here this repo provides them; in the cloud the same team provides them with Terraform and Argo CD.

| Piece | File | Why |
| --- | --- | --- |
| Pod Security `restricted` | [`platform/namespace.yaml`](platform/namespace.yaml) | Rejects root, privileged and other unsafe pods at admission |
| LimitRange, ResourceQuota | [`platform/limits.yaml`](platform/limits.yaml) | A pod without limits gets defaults; the namespace can't take the whole cluster |
| Default-deny NetworkPolicy | [`platform/networkpolicy-default.yaml`](platform/networkpolicy-default.yaml) | Each chart then opens only the traffic it needs |
| Viewer RBAC | [`platform/rbac-viewer.yaml`](platform/rbac-viewer.yaml) | Developers can read pods, logs, Deployments and events; not Secrets, not changes, not exec |
| Admission policies | [`platform/policies/`](platform/policies/) | Only signed images of ours, or PostgreSQL pinned by digest; no `latest`. Enforced by Kyverno, fail closed |
| Secrets | [`platform/secrets/`](platform/secrets/) | SealedSecrets: encrypted in Git, decrypted only by the Sealed Secrets controller in the cluster, deployed by Argo CD like everything else. Random values from `make seal-secrets` (new environment) or `make rotate-admin-key`, never written to disk or printed |
| PostgreSQL | [`platform/postgres.yaml`](platform/postgres.yaml) | Non-root, read-only root filesystem, password from a file, 1 Gi volume. One replica: not highly available |
| metrics-server | Downloaded in `kind-up.sh`, SHA-256 checked | CPU metrics for the HPAs |
| Environment values | [`environments/kind/`](environments/kind/), [`environments/aks/`](environments/aks/) | Each service's settings per environment |

## Failure drills

Thirty-six drills, in four rounds, broke the environments on purpose while a client measured what users saw. Method, numbers and findings: [drills/README.md](drills/README.md).

- **Round 1 (Helm installs):** pod deletion, node drain, load-driven autoscaling, a failing migration, a bad image tag, root and privileged pods, a pod reaching the database, RBAC, and losing the database pod. All nine passed; one found pods piling onto one node after a restart (fixed).
- **Round 2 (Argo CD):** bootstrap from zero, sync order, drift, canary promote and abort, rollback by `git revert`, a migration that can't get its lock, project guardrails and pruning. Two found real defects, both fixed and re-run: an aborted canary kept causing errors (web chart 0.3.0; errors now stop at the abort), and a database lock took the API out of service (API 1.1.2; 0 failed requests in the re-run). Two more were fixed the same day: a rollback stopped at the canary pause (web chart 0.4.0 skips the steps when going back to an older version), and a chart-only release restarted every pod (web chart 0.4.1, API chart 0.2.3).

- **Round 3 (secrets and admission policies):** bootstrap with sealed secrets, unsigned and foreign images, admission time, the policy engine failing, a wrong sealing key, guardrails, secret rotation and a plaintext check. All nine passed in the end. One found that Kyverno failed open when it stopped cleanly (it deletes its webhooks on the way out; fixed with three replicas), and one that re-sealing could have replaced a running database's password (now refused without an explicit flag).
- **Round 4 (AKS, monitoring, canary analysis):** bootstrap from Terraform, drift, access, admission and network policy on AKS, the three canary-analysis outcomes under traffic (a good change promoted, a bad one aborted with failures limited to the canary's share for 74 s, no traffic paused for a person), and an alert from firing to resolved. Found: a kind storage-class name in the AKS values, an alert whose unit test shared its wrong assumption, and a project permission merged in the same commit as the change that needed it.

## Lab here, and the cloud equivalent

| Here (kind; AKS where built) | Azure (AKS) ↔ AWS (EKS) |
| --- | --- |
| kind cluster from `clusters/kind/cluster.yaml`; **built:** AKS from `clusters/aks/terraform/` | Terraform: AKS ↔ EKS with node pools ↔ node groups |
| PostgreSQL StatefulSet | Azure Database for PostgreSQL ↔ Amazon RDS, allowed by address range in the API chart |
| Sealed Secrets, key in a local file | Key Vault ↔ Secrets Manager, through External Secrets or the CSI driver, with workload identity ↔ Pod Identity |
| Kyverno policies, cosign keyless signatures | Azure Policy for AKS with Image Integrity (Ratify), Notation signatures from Key Vault ↔ Kyverno or Gatekeeper with Ratify, AWS Signer; or Kyverno on either |
| Policy reports | Azure Policy compliance and Defender for Containers ↔ Security Hub, or Kyverno reports sent to the SIEM |
| `port-forward` | Gateway API / ingress controller with TLS ↔ AWS Load Balancer Controller |
| metrics-server | Built in on AKS ↔ an add-on on EKS |
| kindnet NetworkPolicy; **built:** Azure CNI overlay with Cilium on AKS | Azure CNI with Cilium ↔ VPC CNI network policies |
| Argo CD installed by `make argocd-up` | Argo CD, or the AKS GitOps extension (Flux) ↔ the EKS Argo CD capability |
| `shopstack-developers` group; **built:** Entra ID sign-in with Azure RBAC on AKS, local accounts disabled | Entra ID groups with Azure RBAC ↔ IAM roles through EKS access entries |
| Self-hosted Prometheus, Alertmanager, Grafana (AKS) | Azure Monitor managed Prometheus and Azure Managed Grafana ↔ Amazon Managed Service for Prometheus and Amazon Managed Grafana; or the same self-hosted stack |

## Out of scope

These environments are a single-person lab: a laptop and a small, often-stopped AKS cluster. The items below are left out on purpose. For each one: what a regulated enterprise (SOX, PCI DSS, HIPAA or similar controls) normally does, and what this repo does instead.

### 1. Automatic version promotion (Argo CD Image Updater)

- **Regulated enterprise practice:** every production change is a reviewed pull request linked to an approved change record (for example a ServiceNow change), with separation of duties: the author can't approve or merge their own change. Automatic version bumps are limited to dev environments. Production syncs are often manual, or allowed only inside sync windows that match the approved change windows.
- **Here:** versions are bumped by hand in pull requests and synced automatically on merge. There's no change-management system, and with one maintainer the code owner approves their own changes, so separation of duties isn't enforced. Argo CD's repository credential is read-only, so nothing in the cluster can write to Git.

### 2. Deployment notifications

- **Regulated enterprise practice:** sync failures and degraded applications page the on-call engineer (PagerDuty or Opsgenie) and post to the team channel. Every deployment is recorded against its change ticket for the audit trail.
- **Here:** status is read from the Argo CD UI and CLI. The audit trail is the Git history: who changed what, when, and through which pull request.

### 3. Single sign-on for Argo CD

- **Regulated enterprise practice:** people sign in through the corporate identity provider (Entra ID ↔ IAM Identity Center, or Okta) with MFA. Identity-provider groups map to Argo CD roles. The local admin account is disabled after bootstrap; a break-glass account is kept in a vault and rotated. Access is reviewed periodically, and login and API audit logs go to the SIEM.
- **Here:** the local admin account, reached through `kubectl port-forward`. Its password is read from the cluster when needed and never written to disk. Every other user gets the read-only role by default.

### 4. Several clusters and ApplicationSets

- **Regulated enterprise practice:** a separate cluster per environment (dev, test, prod), with production in its own subscription ↔ account and network zone. One Argo CD per environment, or a central one with clusters registered, and ApplicationSets that generate the same applications for each cluster. Changes move from dev to prod through Git.
- **Here:** two clusters (kind and AKS), each with its own Argo CD and environment folders (`apps/<env>/`, `environments/<env>/`). Pins are copied per environment and promoted by pull request; no ApplicationSets yet, and AKS is not a separate production subscription or network zone.

### 5. Argo CD managing its own installation, and high availability

- **Regulated enterprise practice:** Argo CD's own configuration lives in Git and upgrades go through pull requests like any other application. It runs in HA mode (several controller and repo-server replicas, Redis HA). Its configuration is backed up and the restore is tested.
- **Here:** Argo CD is installed by a script from a pinned chart version, as a single replica per component, to fit the laptop's memory. Its configuration is in Git (`bootstrap/`), so a rebuilt cluster gets the same setup.

### 6. Blue/green releases

- **Regulated enterprise practice:** used where a release needs sign-off before users see it: the new version runs in full behind a preview address, user acceptance testing signs it off, traffic switches at once, and the old version stays ready for an instant switch back.
- **Here:** a canary only. Blue/green needs a full second set of pods, which this cluster doesn't have the memory for.

### 7. Traffic splitting at a gateway or service mesh, and mTLS

- **Regulated enterprise practice:** a gateway or service mesh sends exact traffic weights to the canary (for example 5%), and can route testers to it by header. A mesh also encrypts and authenticates service-to-service traffic with mTLS, which internal zero-trust standards often require.
- **Here:** Argo Rollouts splits by pod count (1 pod of 4 is about 25%), with no ingress. Service-to-service traffic inside the cluster is plain HTTP, limited by NetworkPolicies to the paths each service needs.

### 8. Canary for the API

- **Regulated enterprise practice:** stateful services use expand-and-contract database migrations, feature flags around new behavior, error rates measured per version, and small first steps. They need a plan for data the canary wrote: aborting a canary rolls back code, not the schema or the data.
- **Here:** only the stateless web tier gets a canary. The API uses a rolling update, and its migrations stay backward compatible, so the old and new versions can run side by side.

### 9. A cloud secret store, and managed sealing keys

- **Regulated enterprise practice:** secrets live in a managed store (Key Vault ↔ Secrets Manager) with access policies, audit logs and automatic rotation; workloads read them through External Secrets or the CSI driver with workload identity ↔ Pod Identity. Any encryption key is HSM- or KMS-backed, rotated on a schedule, and access to it is logged and reviewed.
- **Here:** Sealed Secrets with one key pair for every lab cluster, kept in a local file (mode 600) and loaded into the cluster at bootstrap, with no rotation schedule. Whoever holds that file can read every secret in Git. Rotation of the admin key is manual (a pull request and an API restart); the database password can only change with a new environment.

### 10. Organization-wide admission policies and an exceptions process

- **Regulated enterprise practice:** cluster-wide policies cover every namespace, system ones included, so the platform's own images (Argo CD, the policy engine, Kubernetes add-ons) are verified too. New policies start in audit mode, reports go to the SIEM, and a reviewed exceptions process grants time-limited waivers. Images are referenced by digest, so what was verified is exactly what runs.
- **Here:** namespaced policies for `shopstack` only, enforced from the start (every image here was already signed and pinned). The platform's own images are checked in CI, not at admission. Our images are referenced by version tag: a tag re-pushed between admission and the image pull would run unchecked. No exceptions process.

### 11. Runtime security

- **Regulated enterprise practice:** runtime threat detection (Falco ↔ Defender for Containers ↔ GuardDuty EKS Runtime Monitoring) watches running containers for unexpected processes, file changes and network connections, and running images are re-scanned as new vulnerabilities are published.
- **Here:** images are scanned when they're built (Trivy in the service pipelines), and admission checks what starts. Nothing watches containers after they start.

### 12. Terraform through a pipeline, a private cluster, and ingress

- **Regulated enterprise practice:** Terraform runs only in a pipeline: plan on the pull request, apply after approval, with a workload identity (OIDC) and no long-lived credentials; state access is restricted to that identity. Clusters are private (API server inside the network, reached through a VPN, a jump host or a private agent), in a hub-and-spoke network with egress through a firewall. Users reach services through an ingress or gateway with TLS and a WAF (Application Gateway for Containers ↔ AWS Load Balancer Controller with WAF). Control-plane and container logs go to Log Analytics ↔ CloudWatch or a SIEM, and the control plane has an uptime SLA (Standard tier).
- **Here:** Terraform is applied from the operator's machine (CI checks it). The AKS API server is public but limited to the operator's address, with Entra ID sign-in and local accounts disabled. No ingress: the services are reached by `port-forward`. No Azure Monitor logs, Free tier. The two Trivy findings this causes are accepted in `.trivyignore` with these reasons.

## Layout

```text
clusters/kind/               # kind cluster config (node image pinned by digest) and the root Application
clusters/aks/                # Terraform for AKS, the state-storage script, the root Application
bootstrap/                   # Argo CD values, the AppProjects, the sealing certificate and
                             # upstream projects' signing keys (shared by both environments)
apps/kind/, apps/aks/        # one Argo CD Application per component, with its pinned version
platform/                    # what every namespace gets: guardrails, admission policies, sealed
                             # secrets, the lab PostgreSQL, scrape access, the canary analysis
monitoring/                  # alert rules, dashboards, receiver, network policies, Grafana secret
environments/kind/, aks/     # each environment's values for each service
smoke/                       # the post-deploy smoke gate and the end-to-end smoke test
tests/alerts/                # unit tests for the alert rules (promtool)
drills/                      # drill client and results
scripts/                     # what the make targets run
docs/adr/, docs/runbooks.md  # decisions; one runbook entry per alert
```

## Design decisions

- [ADR 0001](docs/adr/0001-repository-layout-and-ownership.md): one repository per deployable service; the platform team owns the CI templates and the environments.
- [ADR 0002](docs/adr/0002-environments-run-pinned-signed-artifacts.md): environments run pinned, published and signed artifacts.
- [ADR 0003](docs/adr/0003-pull-based-gitops-with-argo-cd.md): Argo CD deploys everything from this repository (read-only access, app of apps, automated sync, project guardrails, one deployment path), and the web tier is released as a canary.
- [ADR 0004](docs/adr/0004-secrets-in-git-and-admission-policies.md): secrets are sealed in Git, and admission policies enforce signed images in the cluster.
- [ADR 0005](docs/adr/0005-a-second-environment-on-aks.md): a second environment on AKS, created by Terraform, and monitoring with automated canary analysis there.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `cosign verify` or `helm show chart` says `403 denied` on a public package | An old `ghcr.io` login in Docker's credentials is refused. The scripts already pull anonymously; for manual commands, `docker logout ghcr.io`. |
| `signature NOT verified` from `make verify` or CI | The chart or image wasn't signed by the shared CI workflows. Don't merge it; check which pipeline published it. |
| An Application stays `OutOfSync` or `Degraded` | `argocd app get <name>` or the UI shows which resource and why; `kubectl -n argocd logs deploy/argocd-repo-server` for rendering errors. |
| After a cluster start, `shopstack` has no web or API pods; the ReplicaSet shows `failed calling webhook ... no endpoints available for service "kyverno-svc"` | The pods were requested before Kyverno was serving, and the policies fail closed. The ReplicaSet retries on a backoff of up to about 16 min. `make aks-start` waits for Kyverno and asks such ReplicaSets to retry; by hand: `kubectl -n shopstack annotate rs <name> retry=now --overwrite`. |
| A new pod's first request times out | The NetworkPolicy for a brand-new pod is programmed a moment after it starts. App pods aren't Ready that early. |
| All replicas on one worker after a drain | Kubernetes doesn't move running pods back after `uncordon`. `kubectl -n shopstack rollout restart deploy/shopstack-api` and `kubectl argo rollouts restart shopstack-web -n shopstack` spread them again. |
| The API sync fails in PreSync | The migration Job failed; the sync stopped before any new pod and the old pods kept serving. `kubectl -n shopstack logs job/shopstack-api-migrate`. |
| A sync fails with `admission webhook ... denied the request: Policy signed-images failed` (or `image-sources`) | The image isn't ours and signed by a released version of the shared image workflow, isn't a release build (a `sha-` image from `main`: the message says `expected GithubWorkflowName to be "release", got "ci"`), or it breaks the source and tag rules. Don't work around the policy: publish the image through the service pipeline and pin that version. `kubectl get policyreport -n shopstack` shows what passed. |
| New `shopstack` pods are refused with `failed calling webhook ... kyverno` | Kyverno isn't answering, and the policies fail closed. Running pods keep serving. `kubectl -n kyverno get pods`; with three replicas it usually recovers on its own. |
| A SealedSecret shows `ErrUnsealFailed` (`kubectl -n shopstack get events`) | It was sealed with another key. The existing Secret is left as it was. Re-seal with this repo's certificate (`make rotate-admin-key`, or `make seal-secrets NEW_ENVIRONMENT=1` for a new environment), or restore the matching private key. |
| `make seal-secrets` refuses to run | The environment's Secrets already exist, and new values would change the database password. To rotate the admin key: `make rotate-admin-key`. |
| HPA shows `cpu: <unknown>` | metrics-server needs about a minute after pods start; check `kubectl top pods -n shopstack`. |
| AKS: kubectl says `Unauthorized`, hangs, or can't connect | Your public address changed (the API server admits only `api_server_authorized_ip_ranges`), or the Azure CLI session expired. Update `personal.auto.tfvars` and `make aks-up`, or `az login`. |
| A sync fails with `... is not permitted in project shopstack` right after a merge that also changed `bootstrap/projects.yaml` | The service Application synced before the `projects` Application. It succeeds on retry; merge permission changes first. |
| AKS: an AnalysisRun is `Inconclusive` and the web Rollout is paused | Fewer than 30 requests reached the canary. With real traffic it decides on its own; otherwise check the dashboard and `kubectl argo rollouts promote` (or `abort`). |
| Pods `Pending` with a quota message | The ResourceQuota is full (20 pods, 3 CPU requested). `kubectl describe quota -n shopstack`. |

## License

Shared as is under the [MIT license](LICENSE): fork it and use it freely. It isn't maintained for outside contributions, so issues and pull requests are turned off.
