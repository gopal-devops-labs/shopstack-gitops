# Runbooks

One entry per alert in [`monitoring/rules.yaml`](../monitoring/rules.yaml). Each alert links here through its `runbook_url`. The commands assume the AKS environment (`kubectl config use-context aks-shopstack`); Grafana and Prometheus are at `make grafana-ui` and `make prometheus-ui`.

**First, always:**
1. **Was something just deployed?** Check the last merge in this repo and `kubectl argo rollouts get rollout shopstack-web -n shopstack`. If a release is in progress, abort it (`kubectl argo rollouts abort shopstack-web -n shopstack`); if it finished, `git revert` it through a pull request.
2. **Is Argo CD healthy?** `kubectl -n argocd get applications`.

Severity: `page` means users are affected now; `ticket` means it needs a person during working hours.

## ShopStackHighErrorRatio

**What:** more than 5% of a service's requests return a 5xx for 2 minutes, at a rate of at least 0.1 requests per second.

**Check:**
- Which routes fail: in Prometheus, `sum by (route, status) (rate(http_requests_total{namespace="shopstack", service="<service>", status=~"5.."}[5m]))`.
- The pods' logs: `kubectl -n shopstack logs -l app.kubernetes.io/name=<service> --since=10m | grep -i error`.
- For the API, the database: `kubectl -n shopstack get pods -l app.kubernetes.io/name=postgres`. A long-running migration holds locks (drills/README.md, round 2).

**Fix:** roll back a recent change; otherwise restart a single bad pod (`kubectl -n shopstack delete pod <pod>`) and open an issue with what you found.

## ShopStackHighLatency

**What:** the 95th-percentile request time of a service is over 1 second for 5 minutes.

**Check:**
- Slow routes: `histogram_quantile(0.95, sum by (route, le) (rate(http_request_duration_seconds_bucket{namespace="shopstack", service="<service>"}[5m])))`.
- CPU throttling and saturation: `kubectl -n shopstack top pods`; the HPA: `kubectl -n shopstack get hpa`. At the maximum replicas, the service needs more capacity (a values change in `environments/aks/`).
- For web, the API's latency: the web tier's time is mostly its API calls (`shopstack_web_api_call_duration_seconds`).

**Fix:** roll back a recent change; raise `maxReplicas` or resources through a pull request if it's load.

## ShopStackWebApiCallsFailing

**What:** more than 5% of the web tier's calls to the API time out, can't connect, or get a 5xx, for 2 minutes. 4xx answers don't count.

**Check:**
- Which outcome: `sum by (outcome, operation) (rate(shopstack_web_api_calls_total{namespace="shopstack"}[5m]))`.
- `unreachable`: is the API Service empty? `kubectl -n shopstack get endpoints shopstack-api`. No ready pods means the API's readiness check fails (database, see above).
- `unreachable` after a network policy change: the API admits only the web tier and the smoke gate (`environments/aks/shopstack-api.values.yaml`, `networkPolicy.ingressFrom`).
- `server_error`: follow ShopStackHighErrorRatio for the API.

## ShopStackTargetDown

**What:** Prometheus can't scrape a running ShopStack pod for 3 minutes.

**Check:**
- The target's error: Prometheus, Status → Targets, filter `shopstack`.
- The pod: `kubectl -n shopstack describe pod <pod>`.
- The network policy: Prometheus reaches the services through `platform/networkpolicy-monitoring.yaml`. A changed port or label in a chart breaks it.

## ShopStackPodRestarting

**What:** a container restarted more than twice in 15 minutes.

**Check:**
- Why: `kubectl -n shopstack describe pod <pod>` (last state: `OOMKilled`, exit code, failed probes); `kubectl -n shopstack logs <pod> --previous`.
- `OOMKilled`: the memory limit is too low for the load; raise it through the service's values.
- Liveness probe failures: the process hangs or the node is overloaded (`kubectl top nodes`).

## ShopStackCanaryAborted

**What:** a Rollout's canary was aborted, by the automated analysis or by a person. All pods run the previous (stable) version, and the Rollout shows `Degraded` until Git changes.

**Check:**
- Why: `kubectl argo rollouts get rollout <name> -n shopstack` shows the failed step; `kubectl -n shopstack get analysisrun` and `kubectl -n shopstack describe analysisrun <run>` show each measurement (error ratio, p95) and the threshold it broke.
- The canary revision on the "ShopStack service health" dashboard, "Web canary" row.

**Fix:** `git revert` the version or settings change through a pull request; Argo CD syncs it and the Rollout returns to Healthy. Don't retry the same version without a fix.
