# ADR 0003: Pull-based GitOps with Argo CD, and canary releases for the web tier

- **Status:** Accepted
- **Date:** 2026-12-17

## Context

Until now a person ran a deploy script from a laptop: it held cluster-admin credentials, checked signatures, and ran `helm upgrade` for each service. That works, but:

- Whoever (or whatever) deploys needs write access to the cluster, so a CI system or a laptop becomes a high-value credential.
- Nothing notices or undoes a manual change in the cluster, so the cluster can drift from this repository without anyone knowing.
- Two paths to the cluster (a script and Git) mean two sources of truth.
- A new web version reached every pod at once; the only protection was the rolling update and the readiness probes.

## Decision

**Argo CD, running inside the cluster, deploys everything from this repository.** A merged pull request to `main` is the only way to change what runs.

1. **Read-only access to Git.** Argo CD reads this repository with a read-only SSH deploy key scoped to this one repository. Its private half goes only into a cluster Secret (and a local copy outside any repository, so a rebuilt cluster can reconnect). Nothing in the cluster can write to Git, and no pipeline holds cluster credentials. A GitHub App would be the enterprise choice when available; a personal access token was rejected because it's tied to a person.
2. **App of apps.** One root Application, applied by hand once, reads plain `Application` files in `apps/kind/`. Adding a file adds a component; deleting it removes it. Sync waves order them: platform pieces and the Rollouts controller, then the API (its migration runs first, as a PreSync hook), then web. ApplicationSets were left for when there are several clusters.
3. **Automated sync with self-heal and prune.** The merged pull request is the approval. Manual changes in the cluster are reverted; resources removed from Git are deleted. The `shopstack` namespace is protected from pruning.
4. **AppProjects as guardrails.** The service project may use only this repository and the published chart registry, only the `shopstack` namespace, and no Secrets, RBAC or cluster-scoped kinds. The platform project gets the cluster-scoped kinds it needs. The built-in `default` project is locked.
5. **One deployment path.** The deploy script was removed. Signature checks moved to this repository's CI (every pinned chart and image, before merge) and, later, to an admission policy in the cluster. Break-glass is pausing auto-sync on an Application, not a second way to deploy.
6. **Canary for the web tier only, built into its chart.** The web chart has an optional mode that renders an Argo Rollouts `Rollout` instead of the Deployment: 25% of the pods, a pause for a person, 50%, 60 s, then the rest. The service team owns and tests it in the chart's CI. A `Rollout` pointing at the chart's Deployment (`workloadRef`) was rejected: the chart's HPA would keep scaling the Deployment back up. The API stays on rolling updates: a canary for a service that migrates a shared database needs more care (see the README's Out of scope).
7. **A post-deploy smoke gate.** A PostSync Job runs read-only end-to-end checks after every sync of the web Application. While a canary is paused, Argo CD keeps the sync open, so the gate tests the finished release.

## Consequences

- The deployment history is this repository's history: who changed what, when, through which reviewed pull request. Rollback is `git revert`.
- Drift is corrected within seconds (measured: 2 s for an edited ConfigMap, 7 s for a deleted NetworkPolicy).
- Argo CD itself is a component to run, upgrade and secure: here a pinned chart installed by a script (about 290 MiB of memory); in production, high availability, single sign-on and its own configuration in Git.
- A paused canary needs an owner: the release, and the smoke gate after it, wait until someone promotes or aborts it. Automated analysis on error rates can replace the manual pause once metrics are collected.
- What the drills found and fixed while adopting this is recorded in [drills/README.md](../../drills/README.md#what-round-2-found): settings shared between canary and stable pods, a readiness check blocked by a database lock, rollbacks going through the canary steps, and chart-only releases restarting every pod.
