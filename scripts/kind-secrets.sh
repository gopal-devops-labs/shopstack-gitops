#!/usr/bin/env bash
# Create the lab Secrets in the shopstack namespace, once:
#   shopstack-postgres  password        PostgreSQL password (random)
#   shopstack-api       database_url    connection URL for the API, using that password
#                       admin_api_key   API admin key (random)
#
# Existing Secrets are kept, so the password always matches the database volume.
# Values are generated in memory and sent to the cluster on stdin: they're never
# written to the repo, printed, or passed on a command line.
#
# Lab only. Sealed Secrets replaces this in the cluster; in the cloud the values
# come from Key Vault or Secrets Manager through External Secrets.
set -euo pipefail

ns=shopstack
# openssl writes a fixed amount and every stage reads all of it, so no stage is
# killed by SIGPIPE (which pipefail would turn into a silent exit).
random() { openssl rand -base64 96 | LC_ALL=C tr -dc 'a-zA-Z0-9' | cut -c "1-$1"; }
exists() { kubectl -n "$ns" get secret "$1" >/dev/null 2>&1; }

apply_secret() {
  # $1 = name, then key=value pairs; builds the manifest on stdin.
  local name="$1"; shift
  {
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n' "$name" "$ns"
    local pair
    for pair in "$@"; do
      printf '  %s: "%s"\n' "${pair%%=*}" "${pair#*=}"
    done
  } | kubectl apply -f - >/dev/null
}

if exists shopstack-postgres; then
  echo "kept     secret/shopstack-postgres"
  password="$(kubectl -n "$ns" get secret shopstack-postgres -o jsonpath='{.data.password}' | base64 -d)"
else
  password="$(random 32)"
  apply_secret shopstack-postgres "password=$password"
  echo "created  secret/shopstack-postgres"
fi

if exists shopstack-api; then
  echo "kept     secret/shopstack-api"
else
  apply_secret shopstack-api \
    "database_url=postgresql://shopstack:${password}@postgres:5432/shopstack" \
    "admin_api_key=$(random 40)"
  echo "created  secret/shopstack-api"
fi
