# shopstack-gitops

The platform team's environment repository for ShopStack, a small three-tier store (web → API → PostgreSQL) used as the workload for DevOps, DevSecOps and platform-engineering labs. It holds what the service teams don't: the cluster, the guardrails every namespace gets, the platform's database, and which **published, signed** version of each service runs in each environment. Its history is the deployment history.

> **About this project:** a personal lab project by Gopal Sudarsanam, built with AI pair-programming (Claude Code). I made the architecture and platform decisions, and I review, test and run every change myself.

Today it runs a 3-node Kubernetes cluster on a laptop (kind) and installs both services with Helm, after verifying their signatures. Argo CD takes over the installation next.

## What runs where

```text
kind cluster "shopstack" (Kubernetes v1.37.0)
├── control-plane          metrics-server
├── worker                 ┐ app pods spread across both workers
└── worker2                ┘ (one replica per node, per revision)

namespace shopstack (Pod Security: restricted, default-deny network)
├── shopstack-web   2–3 pods   chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-web
├── shopstack-api   2–4 pods   chart oci://ghcr.io/gopal-devops-labs/charts/shopstack-api
│                              + migration Job (pre-install/pre-upgrade hook), seed Job
└── postgres-0      StatefulSet, 1 Gi volume (the platform's database, not a service's)
```

Allowed traffic, everything else blocked: anyone → web :8080 → API :8000 → PostgreSQL :5432, plus DNS.

## Run it

| Tool | Version used | Notes |
| --- | --- | --- |
| Docker | Colima, 4 CPUs, 6 GiB | The cluster with both apps and PostgreSQL uses about 1.7 GiB |
| kind | v0.33.0 | The node image is pinned by digest in [`clusters/kind/cluster.yaml`](clusters/kind/cluster.yaml) |
| kubectl | v1.37 | Within one minor version of the cluster |
| Helm | v4.3 | `--rollback-on-failure` is Helm 4's `--atomic` |
| cosign | v3.1 | Verifies every chart and image before it is installed |
| Python | 3.12+ | The smoke test (standard library only) |

```bash
make kind-up        # cluster, metrics-server, namespace guardrails, Secrets, PostgreSQL (about 2.5 min)
make kind-deploy    # verify signatures, then API, then web, at the pinned chart versions (about 1 min)
make kind-test      # end-to-end smoke test through port-forwards: 14 checks, places a test order
make kind-status    # nodes, pods, HPAs, PDBs
make kind-down      # delete the cluster (database and Secrets included)
```

Open the store: `kubectl -n shopstack port-forward svc/shopstack-web 8080:8080`, then <http://localhost:8080>.

Each deploy is `helm upgrade --install --wait --rollback-on-failure`: a release that doesn't become healthy, or whose migration fails, returns to the previous one by itself. To test a chart change before it is published, point `API_CHART_DIR` or `WEB_CHART_DIR` at a local chart; other overrides are listed at the top of [`scripts/kind-deploy.sh`](scripts/kind-deploy.sh).

## Supply-chain controls

- **Pinned versions.** The chart versions this environment runs are set here (`scripts/kind-deploy.sh`; Argo CD Applications next). Each chart pins its image by `appVersion`; there is no `latest`. Promotion and rollback are reviewed one-line changes.
- **Signatures verified before install.** `make kind-deploy` checks each chart and image with cosign against the only trusted signing identity, the shared CI workflows (`gopal-devops-labs/shopstack-ci`), and stops if either check fails. An admission policy (Kyverno) will enforce the same rule inside the cluster.
- **Checked in CI.** Every pull request runs a secret scan of the full history, workflow lint, ShellCheck, Kubernetes schema validation (kubeconform) and a Trivy misconfiguration gate on the platform manifests.

## The platform pieces

The service charts assume these exist. Here this repo provides them; in the cloud the same team provides them with Terraform and Argo CD.

| Piece | File | Why |
| --- | --- | --- |
| Pod Security `restricted` | [`platform/namespace.yaml`](platform/namespace.yaml) | Rejects root, privileged and other unsafe pods at admission |
| LimitRange, ResourceQuota | [`platform/limits.yaml`](platform/limits.yaml) | A pod without limits gets defaults; the namespace can't take the whole cluster |
| Default-deny NetworkPolicy | [`platform/networkpolicy-default.yaml`](platform/networkpolicy-default.yaml) | Each chart then opens only the traffic it needs |
| Viewer RBAC | [`platform/rbac-viewer.yaml`](platform/rbac-viewer.yaml) | Developers can read pods, logs, Deployments and events; not Secrets, not changes, not exec |
| Secrets | [`scripts/kind-secrets.sh`](scripts/kind-secrets.sh) | Random passwords created in the cluster once; never printed, never in git. Sealed Secrets replaces this |
| PostgreSQL | [`platform/postgres.yaml`](platform/postgres.yaml) | Non-root, read-only root filesystem, password from a file, 1 Gi volume. One replica: not highly available |
| metrics-server | Downloaded in `kind-up.sh`, SHA-256 checked | CPU metrics for the HPAs |
| Environment values | [`environments/kind/`](environments/kind/) | Each service's settings for this environment |

## Failure drills

Nine drills broke the environment on purpose while a client measured what users saw: pod deletion, node drain, load-driven autoscaling, a failing migration, a bad image tag, root and privileged pods, a pod reaching the database, RBAC, and losing the database pod. All nine passed; one found and fixed pods piling onto one node after a restart. Method, numbers and findings: [drills/README.md](drills/README.md).

## Lab here, and the cloud equivalent

| Here (kind) | Azure (AKS) ↔ AWS (EKS) |
| --- | --- |
| kind cluster from `clusters/kind/cluster.yaml` | Terraform: AKS ↔ EKS with node pools ↔ node groups |
| PostgreSQL StatefulSet | Azure Database for PostgreSQL ↔ Amazon RDS, allowed by address range in the API chart |
| `kind-secrets.sh` | Key Vault ↔ Secrets Manager, through External Secrets or the CSI driver |
| `port-forward` | Gateway API / ingress controller with TLS ↔ AWS Load Balancer Controller |
| metrics-server | Built in on AKS ↔ an add-on on EKS |
| kindnet NetworkPolicy | Azure CNI with Cilium or Azure NPM ↔ VPC CNI network policies |
| `make kind-deploy` | Argo CD watching this repo |
| `shopstack-developers` group | Entra ID groups with Azure RBAC ↔ IAM roles through EKS access entries |

## Layout

```text
clusters/kind/cluster.yaml   # 1 control plane + 2 workers, node image pinned by digest
platform/                    # what every namespace gets (applied by kind-up)
environments/kind/           # this environment's values for each service
drills/                      # drill client and results
scripts/                     # what the make targets run, and the end-to-end smoke test
docs/adr/                    # decisions
```

## Design decisions

- [ADR 0001](docs/adr/0001-repository-layout-and-ownership.md): one repository per deployable service; the platform team owns the CI templates and the environments.
- [ADR 0002](docs/adr/0002-environments-run-pinned-signed-artifacts.md): environments run pinned, published and signed artifacts.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `cosign verify` or `helm show chart` says `403 denied` on a public package | An old `ghcr.io` login in Docker's credentials is refused. `make kind-deploy` already pulls anonymously; for manual commands, `docker logout ghcr.io`. |
| `signature NOT verified` from `kind-deploy` | The chart or image wasn't signed by the shared CI workflows. Don't deploy it; check which pipeline published it. |
| A new pod's first request times out | The NetworkPolicy for a brand-new pod is programmed a moment after it starts. App pods aren't Ready that early. |
| All replicas on one worker after a drain | Kubernetes doesn't move running pods back after `uncordon`. `kubectl -n shopstack rollout restart deploy/shopstack-api deploy/shopstack-web` spreads them again. |
| `helm upgrade` fails with `pre-upgrade hooks failed` | The migration Job failed; the release rolled back and the old pods kept serving. `kubectl -n shopstack logs job/shopstack-api-migrate`. |
| HPA shows `cpu: <unknown>` | metrics-server needs about a minute after pods start; check `kubectl top pods -n shopstack`. |
| Pods `Pending` with a quota message | The ResourceQuota is full (20 pods, 3 CPU requested). `kubectl describe quota -n shopstack`. |

## License

Shared as is under the [MIT license](LICENSE): fork it and use it freely. It isn't maintained for outside contributions, so issues and pull requests are turned off.
