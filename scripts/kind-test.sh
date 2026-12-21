#!/usr/bin/env bash
# End-to-end smoke test against ShopStack in an environment (kind by default; ENV=aks for AKS):
# port-forward the web and API Services, run the 14-check smoke test with
# --write, then stop the port-forwards.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
python="${PYTHON:-python3}"
web_port="${WEB_PORT:-18080}"
api_port="${API_PORT:-18000}"

kubectl config use-context "${ENV:-kind}-shopstack" >/dev/null
kubectl -n shopstack port-forward service/shopstack-web "$web_port:8080" >/dev/null &
web_pf=$!
kubectl -n shopstack port-forward service/shopstack-api "$api_port:8000" >/dev/null &
api_pf=$!
trap 'kill "$web_pf" "$api_pf" 2>/dev/null || true' EXIT

for _ in $(seq 30); do
  if curl -fsS "http://127.0.0.1:$web_port/healthz" >/dev/null 2>&1 &&
     curl -fsS "http://127.0.0.1:$api_port/healthz" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

"$python" "$root/smoke/smoke_test.py" \
  --web-url "http://127.0.0.1:$web_port" --api-url "http://127.0.0.1:$api_port" --write
