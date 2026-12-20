# shopstack-gitops

The platform team's environment repository for ShopStack, a small three-tier store (web → API → PostgreSQL) used as the workload for DevOps, DevSecOps and platform-engineering labs. It holds what the service teams don't: the cluster, the guardrails every namespace gets, the platform's database, and which **published, signed** version of each service runs in each environment. Its history is the deployment history.

> **About this project:** a personal lab project by Gopal Sudarsanam, built with AI pair-programming (Claude Code). I made the architecture and platform decisions, and I review, test and run every change myself.

It runs a 3-node Kubernetes cluster on a laptop (kind). **Argo CD, inside the cluster, deploys everything from this repo:** a merged pull request is the only way to change what runs. No pipeline or laptop holds deployment credentials, rollback is `git revert`, and manual changes in the cluster are undone automatically. The web tier is released as a **canary** with Argo Rollouts.

## What runs where

```text
kind cluster "shopstack" (Kubernetes v1.37.0)
├── control-plane          metrics-server
├── worker                 ┐ app pods spread across both workers
└── worker2                ┘ (one replica per node, per revision)

namespace argocd          Argo CD: watches this repo's main branch (read-only deploy key)
namespace argo-rollouts   Argo Rollouts controller (canary releases)
namespace sealed-secrets  Sealed Secrets controller (decrypts the SealedSecrets in platform/secrets/)

namespace shopstack (Pod Security: restricted, default-deny network)
├── shopstack-web   4–6 pods   Rollout (canary), chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-web
│                              + smoke-gate Job after every sync (read-only end-to-end checks)
├── shopstack-api   2–4 pods   chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-api
│                              + migration Job before every sync, seed Job after
└── postgres-0      StatefulSet, 1 Gi volume (the platform's database, not a service's)
```

Argo CD applies `apps/kind/` in waves: the Sealed Secrets controller, then platform pieces and the Rollouts controller, then the API (its migration runs before any new pod), then web.

Allowed traffic, everything else blocked: anyone → web :8080 → API :8000 → PostgreSQL :5432, plus DNS.

## Run it

| Tool | Version used | Notes |
| --- | --- | --- |
| Docker | Colima, 4 CPUs, 6 GiB | The running environment uses about 2.9 GiB |
| kind | v0.33.0 | The node image is pinned by digest in [`clusters/kind/cluster.yaml`](clusters/kind/cluster.yaml) |
| kubectl | v1.37 | Within one minor version of the cluster |
| Helm | v4.3 | Installs Argo CD; Argo CD renders the service charts itself |
| argocd CLI, kubectl-argo-rollouts | v3.6.6, v1.11.0 | Optional: status, promote and abort from the terminal |
| cosign | v3.1 | `make verify` |
| kubeseal | v0.41.2 | Only to seal or rotate a secret (`make seal-secrets`, `make rotate-admin-key`) |
| Python | 3.12+ | The smoke test (standard library only) |

```bash
make sealing-key    # once per laptop: the Sealed Secrets key pair (private key stays in ~/.config/shopstack)
make kind-up        # cluster, metrics-server, the namespace and the sealing key
make argocd-up      # Argo CD, the repository credential, the projects and the root Application
make kind-test      # end-to-end smoke test through port-forwards: 14 checks, places a test order
make argocd-ui      # Argo CD UI on http://localhost:8081
make kind-status    # nodes, pods, HPAs, PDBs
make kind-down      # delete the cluster (database and Secrets included)
```

`make argocd-up` needs the private half of this repo's read-only deploy key in `~/.ssh/shopstack-gitops-argocd` (or `ARGOCD_REPO_KEY`); it goes straight into a cluster Secret.

`make kind-up` needs the Sealed Secrets private key that matches [`bootstrap/sealed-secrets/cert.pem`](bootstrap/sealed-secrets/cert.pem). On a new laptop, either restore it into `~/.config/shopstack/` from where it's backed up, or create a new pair with `make sealing-key` and re-seal the secrets with `make seal-secrets NEW_ENVIRONMENT=1` (a pull request; the new cluster starts with an empty database).

Open the store: `kubectl -n shopstack port-forward svc/shopstack-web 8080:8080`, then <http://localhost:8080>.

### Change what runs

Every change is a pull request to `main`; Argo CD applies it after the merge.

| To | Change |
| --- | --- |
| Deploy a new chart version | `targetRevision` in `apps/kind/<service>.yaml` |
| Change a setting | `environments/kind/<service>.values.yaml` |
| Roll back | `git revert` the change. A web rollback to an older version skips the canary steps |
| Promote or abort a web canary | `kubectl argo rollouts promote shopstack-web -n shopstack` (or `abort`), or the Argo CD UI |
| Stop changes during an incident (break-glass) | Turn off auto-sync for the Application in Argo CD, fix, then turn it back on |

## Supply-chain controls

- **Pinned versions.** Each Application pins its chart version; each chart pins its image by `appVersion`; there is no `latest`. Promotion and rollback are reviewed one-line changes.
- **Signatures and digests checked before merge.** `make verify` (and CI on every pull request) checks each of our charts and images with cosign against the only trusted signing identity, the shared CI workflows (`gopal-devops-labs/shopstack-ci`). Upstream charts that aren't signed (Argo CD, Argo Rollouts) are pinned by digest and checked against it. An admission policy (Kyverno) will enforce the signature rule inside the cluster.
- **Least privilege for Argo CD.** It reads this repo with a read-only deploy key. AppProjects limit what each group of Applications may deploy: the service projects can use only their charts and this repo, only the `shopstack` namespace, and can't create Secrets, Roles or anything cluster-wide. The built-in `default` project is locked.
- **Checked in CI.** Every pull request runs a secret scan of the full history, workflow lint, ShellCheck, schema validation of every manifest including the Argo CD and Rollouts resources (kubeconform), a Trivy misconfiguration gate, the signature checks, and lint of the smoke test.

## The platform pieces

The service charts assume these exist. Here this repo provides them; in the cloud the same team provides them with Terraform and Argo CD.

| Piece | File | Why |
| --- | --- | --- |
| Pod Security `restricted` | [`platform/namespace.yaml`](platform/namespace.yaml) | Rejects root, privileged and other unsafe pods at admission |
| LimitRange, ResourceQuota | [`platform/limits.yaml`](platform/limits.yaml) | A pod without limits gets defaults; the namespace can't take the whole cluster |
| Default-deny NetworkPolicy | [`platform/networkpolicy-default.yaml`](platform/networkpolicy-default.yaml) | Each chart then opens only the traffic it needs |
| Viewer RBAC | [`platform/rbac-viewer.yaml`](platform/rbac-viewer.yaml) | Developers can read pods, logs, Deployments and events; not Secrets, not changes, not exec |
| Secrets | [`platform/secrets/`](platform/secrets/) | SealedSecrets: encrypted in Git, decrypted only by the Sealed Secrets controller in the cluster, deployed by Argo CD like everything else. Random values from `make seal-secrets`, never written to disk or printed |
| PostgreSQL | [`platform/postgres.yaml`](platform/postgres.yaml) | Non-root, read-only root filesystem, password from a file, 1 Gi volume. One replica: not highly available |
| metrics-server | Downloaded in `kind-up.sh`, SHA-256 checked | CPU metrics for the HPAs |
| Environment values | [`environments/kind/`](environments/kind/) | Each service's settings for this environment |

## Failure drills

Eighteen drills, in two rounds, broke the environment on purpose while a client measured what users saw. Method, numbers and findings: [drills/README.md](drills/README.md).

- **Round 1 (Helm installs):** pod deletion, node drain, load-driven autoscaling, a failing migration, a bad image tag, root and privileged pods, a pod reaching the database, RBAC, and losing the database pod. All nine passed; one found pods piling onto one node after a restart (fixed).
- **Round 2 (Argo CD):** bootstrap from zero, sync order, drift, canary promote and abort, rollback by `git revert`, a migration that can't get its lock, project guardrails and pruning. Two found real defects, both fixed and re-run: an aborted canary kept causing errors (web chart 0.3.0; errors now stop at the abort), and a database lock took the API out of service (API 1.1.2; 0 failed requests in the re-run). Two more were fixed the same day: a rollback stopped at the canary pause (web chart 0.4.0 skips the steps when going back to an older version), and a chart-only release restarted every pod (web chart 0.4.1, API chart 0.2.3).

## Lab here, and the cloud equivalent

| Here (kind) | Azure (AKS) ↔ AWS (EKS) |
| --- | --- |
| kind cluster from `clusters/kind/cluster.yaml` | Terraform: AKS ↔ EKS with node pools ↔ node groups |
| PostgreSQL StatefulSet | Azure Database for PostgreSQL ↔ Amazon RDS, allowed by address range in the API chart |
| Sealed Secrets, key in a local file | Key Vault ↔ Secrets Manager, through External Secrets or the CSI driver, with workload identity ↔ Pod Identity |
| `port-forward` | Gateway API / ingress controller with TLS ↔ AWS Load Balancer Controller |
| metrics-server | Built in on AKS ↔ an add-on on EKS |
| kindnet NetworkPolicy | Azure CNI with Cilium or Azure NPM ↔ VPC CNI network policies |
| Argo CD installed by `make argocd-up` | Argo CD, or the AKS GitOps extension (Flux) ↔ the EKS Argo CD capability |
| `shopstack-developers` group | Entra ID groups with Azure RBAC ↔ IAM roles through EKS access entries |

## Out of scope

This environment is a single-person lab on one laptop. The items below are left out on purpose. For each one: what a regulated enterprise (SOX, PCI DSS, HIPAA or similar controls) normally does, and what this repo does instead.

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
- **Here:** one kind cluster and one environment folder (`environments/kind/`). The layout leaves room for `aks/` and `eks/` next to `kind/`.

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

## Layout

```text
clusters/kind/cluster.yaml   # 1 control plane + 2 workers, node image pinned by digest
bootstrap/                   # Argo CD values, the AppProjects, the root Application, the sealing
                             # certificate and upstream projects' signing keys
apps/kind/                   # one Argo CD Application per component, with its pinned version
platform/                    # what every namespace gets: guardrails, the lab PostgreSQL
environments/kind/           # this environment's values for each service
smoke/                       # the post-deploy smoke gate and the end-to-end smoke test
drills/                      # drill client and results
scripts/                     # what the make targets run
docs/adr/                    # decisions
```

## Design decisions

- [ADR 0001](docs/adr/0001-repository-layout-and-ownership.md): one repository per deployable service; the platform team owns the CI templates and the environments.
- [ADR 0002](docs/adr/0002-environments-run-pinned-signed-artifacts.md): environments run pinned, published and signed artifacts.
- [ADR 0003](docs/adr/0003-pull-based-gitops-with-argo-cd.md): Argo CD deploys everything from this repository (read-only access, app of apps, automated sync, project guardrails, one deployment path), and the web tier is released as a canary.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `cosign verify` or `helm show chart` says `403 denied` on a public package | An old `ghcr.io` login in Docker's credentials is refused. The scripts already pull anonymously; for manual commands, `docker logout ghcr.io`. |
| `signature NOT verified` from `make verify` or CI | The chart or image wasn't signed by the shared CI workflows. Don't merge it; check which pipeline published it. |
| An Application stays `OutOfSync` or `Degraded` | `argocd app get <name>` or the UI shows which resource and why; `kubectl -n argocd logs deploy/argocd-repo-server` for rendering errors. |
| A new pod's first request times out | The NetworkPolicy for a brand-new pod is programmed a moment after it starts. App pods aren't Ready that early. |
| All replicas on one worker after a drain | Kubernetes doesn't move running pods back after `uncordon`. `kubectl -n shopstack rollout restart deploy/shopstack-api` and `kubectl argo rollouts restart shopstack-web -n shopstack` spread them again. |
| The API sync fails in PreSync | The migration Job failed; the sync stopped before any new pod and the old pods kept serving. `kubectl -n shopstack logs job/shopstack-api-migrate`. |
| HPA shows `cpu: <unknown>` | metrics-server needs about a minute after pods start; check `kubectl top pods -n shopstack`. |
| Pods `Pending` with a quota message | The ResourceQuota is full (20 pods, 3 CPU requested). `kubectl describe quota -n shopstack`. |

## License

Shared as is under the [MIT license](LICENSE): fork it and use it freely. It isn't maintained for outside contributions, so issues and pull requests are turned off.
