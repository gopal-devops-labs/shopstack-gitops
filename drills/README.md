# Failure drills

Nine drills that break the kind environment on purpose and measure what users see, run on **2026-12-16** against the kind cluster (Kubernetes v1.37.0, 1 control plane and 2 workers), with both releases installed from GHCR: charts `shopstack-api` and `shopstack-web` **0.1.1**, images `shopstack-api:1.1.1` and `shopstack-web:1.1.0`, all signatures verified with `cosign verify` first.

## How traffic was measured

[`client.yaml`](client.yaml) adds a drill client: a pod (the web image, Pod Security `restricted`) whose NetworkPolicy lets it reach only the web tier. `load.py` sends `GET /` to the web Service from N threads; the home page calls the API, which reads PostgreSQL, so each request crosses all three tiers. A request fails on any status other than 200 or on a connection error or timeout (5 s).

```bash
kubectl apply -f drills/client.yaml
kubectl -n shopstack exec drill-client -- python /drill/load.py --seconds 60 --workers 1 --pause 0.2
kubectl delete -f drills/client.yaml
```

The client's first request after it starts can time out while its NetworkPolicy is being programmed (seen once). Baseline after that: 1,684 of 1,684 requests in 30 s.

## Results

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

## What the drills found

- **Pods piled up on one node after a rollout.** After the drain, a `kubectl rollout restart` put all four app pods on `worker2`: the topology spread counted the old revision's pods, which were about to go. Fixed in chart **0.1.1** with `matchLabelKeys: [pod-template-hash]`; two restarts afterwards left one pod of each tier per worker. Kubernetes also doesn't move pods back after an uncordon; a rollout restart (or the descheduler) does.
- **The drill load triggered the HPA by accident.** The first run of drill 1 (4 workers) scaled the API to 4, so a scale-down ran during the drill. It was re-run with light load.
- **Web is the bottleneck under load,** at about 420% of its CPU request even at its maximum of 3 pods while the API had headroom.
- **One database replica means a short outage on restart** (about 3 s here). High availability would need a PostgreSQL operator (CloudNativePG) or a managed service (Azure Database for PostgreSQL, Amazon RDS).
