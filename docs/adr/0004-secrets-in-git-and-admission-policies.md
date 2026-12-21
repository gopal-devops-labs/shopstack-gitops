# ADR 0004: Secrets sealed in Git, and admission policies in the cluster

- **Status:** Accepted
- **Date:** 2026-12-20

## Context

After [ADR 0003](0003-pull-based-gitops-with-argo-cd.md) two gaps were left:

- **Secrets were created by a script outside GitOps.** They weren't in Git, weren't reviewed, and a rebuilt cluster got new random passwords. Argo CD didn't manage them.
- **Signatures were checked only before merge,** in this repository's CI. Anyone with rights to create pods in the namespace, or a compromised controller, could start an unsigned or foreign image. The cluster itself didn't enforce the rule.

A smaller gap: the AppProjects were applied only by the bootstrap script, so a project change merged to `main` never reached a running cluster.

## Decision

1. **Secrets are SealedSecrets in Git** (Bitnami Sealed Secrets). They are encrypted with the controller's public certificate, committed through a pull request, and decrypted only by the controller in the cluster. They use strict scope, so each one decrypts only under its own name and namespace.
   - Values are random, generated in a pipe, and never written to disk or printed.
   - One key pair is used for every lab cluster. The private key is kept outside Git (a local file, mode 600) and loaded by `make kind-up` before the controller starts. The controller never generates or rotates its own. Rebuilds stay one command and Git doesn't churn; it mirrors restoring the key from a vault in disaster recovery.
   - External Secrets with a cloud secret store is the enterprise answer (README, Out of scope). Locally it would need a second system holding the real values.
2. **Kyverno enforces two policies in the `shopstack` namespace,** both `Enforce` and fail closed (`failurePolicy: Fail`):
   - **signed-images:** every `ghcr.io/gopal-devops-labs/*` image, in containers and init containers, needs a keyless cosign signature from a released version (`vN` tag) of the shared image workflow. This is the same identity `make verify` requires before merge. *Narrowed on 2026-12-21:* the signing certificate must also show the service's `release` workflow, so builds from `main` are refused (drills round 4).
   - **image-sources:** images come only from our registry, or are the official PostgreSQL image pinned by digest. A version tag or digest is required, and `latest` is refused.
   - **Namespaced policy kinds** (`NamespacedImageValidatingPolicy`, `NamespacedValidatingPolicy`). They give the smallest blast radius and need no cluster-wide grant. Kyverno 1.20 no longer enforces the older `Policy`/`ClusterPolicy` kinds.
   - **Validate only.** Kyverno doesn't rewrite image tags to digests, because Argo CD would see its objects changed.
   - **Platform-owned.** The policies are deployed by the platform project; the service project can't create or change them.
   - **Applied before any workload.** The policies sit in an early sync wave, and Argo CD treats them as healthy only once Kyverno reports their webhook configured.
3. **Kyverno runs three admission replicas** (its documented minimum for high availability), with a PodDisruptionBudget. A Kyverno pod that stops cleanly deletes the webhooks; with one replica, a restart or node drain left the namespace unchecked (drills, round 3).
4. **Argo CD manages the AppProjects** through a `projects` Application, with self-heal and no prune. The bootstrap script still applies them once on a new cluster.
5. **Upstream controllers are verified like our own artifacts.** The Sealed Secrets and Kyverno images are pinned by digest. CI checks them against their projects' signatures: a published public key for Sealed Secrets, keyless release signatures for Kyverno. Their charts aren't signed, so their digests are recorded and checked.

## Consequences

- Every change, secrets included, goes through one reviewed path, and the Git history is the audit trail. Rotating the API admin key is `make rotate-admin-key`, a pull request, and an API restart.
- Whoever holds the sealing private key can read every secret in Git. It must be backed up (a password manager or vault) and never committed. Losing it means re-sealing everything for a new environment.
- A database password can't be rotated by re-sealing alone: PostgreSQL keeps the password from its first start. The script refuses to replace a running environment's values without an explicit flag.
- Each pod of ours costs about 3 s of admission time for the signature check. That's fine at this scale; a cluster that starts hundreds of pods at once would want Kyverno's verification cache tuned and more replicas.
- **The images are checked as referenced, by version tag.** A tag re-pushed between admission and the image pull would run unchecked. Referencing images by digest in the chart values closes that gap.
- If Kyverno hangs or crashes, new pods in `shopstack` are refused and running pods keep serving. Scaling Kyverno to zero (like uninstalling it) removes the checks. Only the platform project, through Git, can do that.
