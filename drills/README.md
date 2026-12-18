# Failure drills

Drills that break the kind environment on purpose and measure what users see. They ran in two rounds:

- **[Round 1](#round-1-helm-installs-2026-12-16), 2026-12-16:** nine drills against the services installed with Helm: pods, nodes, autoscaling, migrations, rollbacks, admission, network and RBAC.
- **[Round 2](#round-2-argo-cd-and-canary-releases-2026-12-17-and-18), 2026-12-17 and 18:** nine drills of the GitOps setup: bootstrap from zero, sync order, drift, canary promote and abort, rollback by `git revert`, a failing migration, and the project guardrails.

Both rounds ran on the kind cluster (Kubernetes v1.37.0, 1 control plane and 2 workers), with every chart and image installed from GHCR and its signature verified with `cosign verify` first.

## How traffic was measured

[`client.yaml`](client.yaml) adds a drill client: a pod (the web image, Pod Security `restricted`) whose NetworkPolicy lets it reach only the web tier. `load.py` sends `GET /` to the web Service from N threads; the home page calls the API, which reads PostgreSQL, so each request crosses all three tiers. A request fails on any status other than 200 or on a connection error or timeout (5 s).

```bash
kubectl apply -f drills/client.yaml
kubectl -n shopstack exec drill-client -- python /drill/load.py --seconds 60 --workers 1 --pause 0.2
kubectl delete -f drills/client.yaml
```

The client's first request after it starts can time out while its NetworkPolicy is being programmed (seen once). Baseline after that: 1,684 of 1,684 requests in 30 s.

## Round 1: Helm installs (2026-12-16)

Charts `shopstack-api` and `shopstack-web` **0.1.1**, images `shopstack-api:1.1.1` and `shopstack-web:1.1.0`, installed with `helm upgrade --install`.

### Results

| # | Drill | Expected | Result |
| --- | --- | --- | --- |
| 1 | Delete an API pod during a request loop | Replaced within seconds; no failed requests | **Pass.** 268 of 268 requests OK. Replacement created about 4 s after the delete and Ready 4 s later. |
| 2 | `kubectl drain` a worker | Store stays up; eviction waits on the PDB; pods move | **Pass.** Draining `worker2` (app pods): 336 of 336 OK, pods moved to `worker`. Then, with `worker2` still cordoned, draining `worker`: the second pod of each tier was refused 5 times with "Cannot evict pod as it would violate the pod's disruption budget" (`ALLOWED DISRUPTIONS 0`), 227 of 227 OK; uncordon let the pending pods start. |
| 3 | CPU load on the API | HPA above 2, then back down | **Pass.** 8 workers, about 92 requests/s for 3 min, 16,522 of 16,522 OK. Within about 30 s the API went 2 → 4 and web 2 → 3 (both their maximum); about 75 s after the load stopped, both were back at 2 (scale-down window 60 s on kind). |
| 4 | Upgrade with a failing migration | Upgrade fails; old pods keep serving | **Pass.** An exclusive lock on `alembic_version` held the migration until its 30 s deadline (`DeadlineExceeded`). The pre-upgrade hook failed, Helm rolled back (revision 4 failed, 5 "Rollback to 3"), the same two API pods kept running, 343 of 343 OK. |
| 5 | Bad image tag, then `helm rollback` | Automatic rollback; manual rollback works | **Pass.** Web upgrade to tag `9.9.9-does-not-exist`: the new pod hit `ErrImagePull`, both old pods stayed Ready (`maxUnavailable: 0`), Helm rolled back after 90 s. A good upgrade (revision 6) was then undone with `helm rollback` (revision 7). 876 of 876 OK across both. Smoke test 14/14 afterwards. |
| 6 | Root pod in the namespace | Rejected | **Pass.** A pod compliant except `runAsUser: 0`: rejected (`runAsUser=0`, `runAsNonRoot != true`). A privileged pod: rejected with 5 violations. Neither was created. |
| 7 | Web pod → PostgreSQL | Times out | **Pass.** Web pod and drill client: timeout after 5 s. API pod (control): connected in 0.04 s. |
| 8 | `kubectl auth can-i` | Developers read-only; workloads have no API rights | **Pass,** 15 of 15. Viewer (group `shopstack-developers`): list pods, read logs, list Deployments and events yes; read Secrets, delete pods, exec, patch Deployments, other namespaces no. ServiceAccounts `shopstack-api` and `shopstack-web`: nothing allowed; app pods mount no token. |
| 9 | Delete the PostgreSQL pod | Orders kept | **Pass.** 2 orders before and after, same volume. Pod Ready again in about 3 s; 2 of 395 requests got the web tier's 503 page in that window, then the API's connection pool recovered by itself. |

### What round 1 found

- **Pods piled up on one node after a rollout.** After the drain, a `kubectl rollout restart` put all four app pods on `worker2`: the topology spread counted the old revision's pods, which were about to go. Fixed in chart **0.1.1** with `matchLabelKeys: [pod-template-hash]`; two restarts afterwards left one pod of each tier per worker. Kubernetes also doesn't move pods back after an uncordon; a rollout restart (or the descheduler) does.
- **The drill load triggered the HPA by accident.** The first run of drill 1 (4 workers) scaled the API to 4, so a scale-down ran during the drill. It was re-run with light load.
- **Web is the bottleneck under load,** at about 420% of its CPU request even at its maximum of 3 pods while the API had headroom.
- **One database replica means a short outage on restart** (about 3 s here). High availability would need a PostgreSQL operator (CloudNativePG) or a managed service (Azure Database for PostgreSQL, Amazon RDS).

## Round 2: Argo CD and canary releases (2026-12-17 and 18)

Argo CD 3.6.6 deploying everything from this repo, Argo Rollouts 1.11.0 releasing the web tier as a canary (25%, pause for a person, 50%, 60 s, 100%). Every change in a drill was a pull request merged to `main`; nobody ran `kubectl apply` or `helm` against the services. Versions at the start: web chart 0.2.0 (image 1.1.1), API chart 0.2.1 (image 1.1.1).

### Results

| # | Drill | Expected | Result |
| --- | --- | --- | --- |
| 1 | Bootstrap from zero | One command per layer, no manual applies | **Pass.** `make kind-up` 1 min 48 s, `make argocd-up` 1 min 16 s, then all five Applications Synced and Healthy about 2 min 40 s after the root Application. The whole environment used about 2.85 GiB of memory (Argo CD about 290 MiB, Rollouts about 30 MiB). |
| 2 | Deployment order | Database, migration, API, web, smoke gate | **Pass.** Pod and Job start times: PostgreSQL → migration Job → API pods → seed Job → web pods → smoke gate (11 of 11 checks). |
| 3 | Drift: change the cluster by hand | Argo CD puts it back | **Pass.** An edited API ConfigMap was reverted in 2 s; a deleted `default-deny` NetworkPolicy was back within 7 s. A manual `kubectl scale` is undone by the HPA rather than Argo CD, because the charts leave the replica count to the HPA. |
| 4 | Canary release, then promote ([#4](https://github.com/gopal-devops-labs/shopstack-gitops/pull/4)) | Pauses at 25%; promotion finishes it | **Pass.** At the pause, 13 of 40 sampled requests came from the new version. While the Rollout is paused, Argo CD keeps the sync running, so the post-deploy smoke gate waits for the promotion instead of testing a half-released version. The drill load scaled web from 4 to 6 pods and the canary from 1 to 2, keeping its share near 25%. Promotion to 100% took 93 s. |
| 5 | Canary with a bad setting, then abort ([#9](https://github.com/gopal-devops-labs/shopstack-gitops/pull/9), revert [#10](https://github.com/gopal-devops-labs/shopstack-gitops/pull/10)) | Errors stop when the canary is aborted | **Pass on the second run** (see the first finding below). 18,167 requests, 366 failed, all between the canary starting and 8 s after the abort, none after it, with the HPA at 6 pods. The revert pull request then recovered without restarting anything. |
| 6 | Roll back with `git revert` ([#5](https://github.com/gopal-devops-labs/shopstack-gitops/pull/5)) | The previous version returns | **Pass, with a finding.** The rollback went through the canary steps too and stopped at 25%, waiting for a person; `kubectl argo rollouts promote --full` finished it in 33 s. Drills 4 and 6 together: 19,436 requests, 0 failed. **Re-run with web chart 0.4.0** ([#20](https://github.com/gopal-devops-labs/shopstack-gitops/pull/20)): no pause; every pod was back on the previous version 30 s after Argo CD started the sync, 46 s after the merge. A request loop over that whole session (the chart upgrades below, two canaries and this rollback): 24,034 requests, 0 failed. |
| 7 | Release while the migration can't get its lock ([#14](https://github.com/gopal-devops-labs/shopstack-gitops/pull/14), revert [#15](https://github.com/gopal-devops-labs/shopstack-gitops/pull/15)) | Migration fails; nothing new is deployed; the store keeps serving | **Pass on the second run** (see the second finding). An exclusive lock on the migration table, held for 7 min: the migration hit its deadline, Argo CD retried the sync 3 times, no new API pod started until the lock was released, then the release went out. 20,201 requests, 0 failed. |
| 8 | Project guardrails | Service Applications can't leave their lane | **Pass.** Test Applications in the `shopstack` project pointing at another namespace or another repository were refused (`InvalidSpecError`), and so were cluster-scoped kinds (Namespace, AppProject, Application). |
| 9 | Prune | A resource removed from Git is removed from the cluster | **Pass.** When chart 0.3.0 dropped the web ConfigMap, Argo CD deleted it from the cluster. |

### What round 2 found

- **An aborted canary kept causing errors.** On the first run of drill 5 ([#6](https://github.com/gopal-devops-labs/shopstack-gitops/pull/6), revert [#7](https://github.com/gopal-devops-labs/shopstack-gitops/pull/7)), 3,480 of 12,804 requests failed and the errors went on after the abort. The web chart kept its settings in one ConfigMap shared by both versions, so the canary's bad setting replaced the stable version's too; stable pods that started during the canary (HPA scale-up) read it. Recovery needed the revert plus a restart. **Fixed in web chart 0.3.0** ([#8](https://github.com/gopal-devops-labs/shopstack-gitops/pull/8)): settings are environment variables in the pod template, so each version carries its own and an abort really returns to the old settings. The release of 0.3.0 itself: 11,073 requests, 1 timeout.
- **A database lock took the API out of service.** On the first run of drill 7 ([#11](https://github.com/gopal-devops-labs/shopstack-gitops/pull/11), revert [#12](https://github.com/gopal-devops-labs/shopstack-gitops/pull/12)), Argo CD did the right thing, but 419 of 2,320 requests failed: the API's readiness check reads the migration table, waited behind the lock until the probe timed out, and the API pods left the Service. Round 1's version of this drill had no failed requests, so the problem first showed up here. **Fixed in API 1.1.2** ([#13](https://github.com/gopal-devops-labs/shopstack-gitops/pull/13)): the readiness check waits at most 0.5 s for a lock, and a pod that has already seen the schema stays ready and reports `schema_locked: true`. The rerun above had no failed requests.
- **A rollback was treated like any other release.** To Argo Rollouts, `git revert` is a new revision, so it went through the canary steps and waited at the pause. That's a safe default, but during an incident the way back should be quick. **Fixed in web chart 0.4.0:** the Rollout's `rollbackWindow` (2 revisions) sends a return to an older version straight to 100%. Reverting the revert ([#21](https://github.com/gopal-devops-labs/shopstack-gitops/pull/21)), which releases the newer version again, still went through the steps: Argo Rollouts counts a release as a rollback only when the target ReplicaSet is older than the stable one. That is the safer behavior, and the chart's documentation now says so (0.4.2).
- **A chart-only release restarted every pod.** Pinning web chart 0.4.0 ([#17](https://github.com/gopal-devops-labs/shopstack-gitops/pull/17)) started a canary although the pods were unchanged: the only difference between the two pod templates was the `helm.sh/chart` label, which carries the chart version. The API chart had the same label, plus a config checksum that hashed it, so each chart release rolled the API too. **Fixed in web chart 0.4.1 and API chart 0.2.3:** pod templates no longer carry the chart version, and the checksum covers only the settings. Pinning web chart 0.4.2 ([#22](https://github.com/gopal-devops-labs/shopstack-gitops/pull/22)) then changed the other objects' labels and left the Rollout at the same revision, with no canary.
- **Promotion waits for a person, and Argo CD shows it.** While the canary is paused the Application is `Suspended` and the sync stays open. That's intended (the smoke gate runs only on a finished release), but it means a paused canary needs an owner: someone has to promote or abort it.
