# ADR 0001: One repository per deployable service; the platform owns CI templates and environments

- **Status:** Accepted
- **Date:** 2026-11-16, revised 2026-12-15 and 2026-12-17

## Context

ShopStack started (v0.1.0) as one repository with the web and API tiers side by side. They shared no code, but they shared one test run, one version and one history, and the web tests imported the API's code to run it in-process: a hidden dependency between tiers.

In most enterprises each service is owned by a different team, with its own repository, owners, pipeline, versions and release schedule. A shared repository that several teams must change to ship their own service creates friction and hidden coupling. The lab copies the enterprise model, so the platform work (pipelines, GitOps, promotion, guardrails) meets the same problems as the real world.

## Decision

| Repository | Owner | Contains |
| --- | --- | --- |
| `shopstack-api`, `shopstack-web` | Each service team | Code, tests, Dockerfile, Helm chart, a local Compose stack, the API contract (published by the API, pinned by the web tier), CODEOWNERS, CHANGELOG and SemVer tags |
| `shopstack-ci` | Platform team | Reusable GitHub Actions workflows (checks, image build, scan, SBOM, signing, chart publishing), consumed by version (`@v1`) |
| `shopstack-gitops` (this repo) | Platform team | Clusters, namespace guardrails, platform services, and per-environment values with the chart versions each environment runs |

- **No system or aggregator repository.** Nothing a service needs to build, test, run or release lives outside its own repository.
- **Teams integrate through published artifacts only:** the API's OpenAPI contract, signed images and signed charts on GHCR, and a runtime address (`shopstack-api:8000` on the shared Compose network, the `shopstack-api` Service on Kubernetes).
- **The database is not a repository.** The API owns the schema and migrations; the platform provides the database server (a StatefulSet in the lab cluster, Azure Database for PostgreSQL ↔ Amazon RDS in the cloud).
- Cloud infrastructure (Terraform for AKS ↔ EKS, networking, the managed database) goes in separate platform repositories, one per cloud.

## History

- **Nov 16:** services split into their own repositories; a system repository kept architecture notes, an end-to-end smoke test and a run-everything script.
- **Dec 15:** Helm charts moved into each service repository. A separate repository for the container setup was merged into the system repository, because a chart for all services in a shared repository meant every team changed its deployment through someone else's repository.
- **Dec 17:** the system repository was retired. Each service got its own Compose stack; the kind cluster, guardrails, environment values, end-to-end smoke test and failure drills moved here, to the platform team's repository.

## Consequences

- **Good:** independent releases and rollbacks; clear ownership; pipelines build only what changed; access can differ per repository; environment changes (versions, settings) are reviewed by the platform team in one place, which is what Argo CD watches.
- **Cost:** a change across both tiers needs two pull requests and a release order (API first). Small helpers are copied rather than shared, to avoid a private package feed. Running the whole store locally means starting two Compose projects.
- **Mitigation:** the contract is tested on both sides; the deploy order is enforced here (Helm now, Argo CD sync waves next), and the end-to-end smoke test runs here against each environment.

## Alternatives considered

- **Monorepo with path-filtered pipelines.** Also common: atomic cross-service changes, one toolchain, easy refactoring. Rejected here only because the goal is to practise the polyrepo model most target employers use. Rule of thumb: choose by team structure and how often services change together.
- **Git submodules.** They pin exact commits, confuse most developers and fight with independent release tags.
- **One umbrella Helm chart for the whole store.** The tiers share no runtime dependency that needs one chart, and it would put every team's deployment in one place.
