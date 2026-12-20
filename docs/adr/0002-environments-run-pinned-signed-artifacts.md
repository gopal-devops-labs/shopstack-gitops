# ADR 0002: Environments run pinned, published and signed artifacts

- **Status:** Accepted
- **Date:** 2026-12-17

## Context

An environment must be reproducible and auditable: anyone should be able to tell, from this repository alone, exactly what runs where, and every artifact must be traceable to the pipeline that built it. Deploying from a developer's checkout or a moving tag (`latest`) breaks both.

## Decision

- Environments install **published charts** from `oci://ghcr.io/gopal-devops-labs/charts`, at a **chart version pinned in this repository** (each Argo CD Application's `targetRevision` in `apps/<environment>/`; before Argo CD, a deploy script). Each chart pins its image by `appVersion`; an environment may override the image tag, never to `latest`.
- A version changes only through a pull request here, so the history of this repository is the deployment history.
- Charts and images are **signed in CI with cosign keyless**, with the shared workflows in `shopstack-ci` as the only trusted signing identity. Signatures are verified before a pull request can merge (CI, `make verify`); an admission policy (Kyverno) will enforce it in the cluster (in place since 2026-12-20: [ADR 0004](0004-secrets-in-git-and-admission-policies.md)).
- An unpublished chart or an unsigned local image is never deployed through this repository. A service team tests a chart change in its own repo (CI renders and scans it) or with `helm install` on a scratch cluster before releasing it.

## Consequences

- Promotion between environments is a one-line version change in a reviewed pull request; rollback is reverting it.
- A chart change reaches an environment only after its pipeline has linted, scanned, versioned, published and signed it.
- The platform team needs to know when new versions are published; Dependabot-style update pull requests or Argo CD Image Updater can automate that later.
