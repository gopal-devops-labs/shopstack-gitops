#!/usr/bin/env bash
# Write the lab Secrets as SealedSecrets in platform/secrets/, encrypted with the public
# certificate in bootstrap/sealed-secrets/cert.pem. Commit the result through a pull request;
# Argo CD applies it and the controller in the cluster decrypts it.
#
# Values are random and exist only in this script's pipes: never written to disk or printed.
#
#   seal-secrets.sh all [--replace] every Secret, new values, for a new environment only. PostgreSQL
#                                   takes its password only when its volume is first created, so
#                                   new values for a running environment break the API's database
#                                   login. Refuses to overwrite existing files without --replace.
#   seal-secrets.sh admin_api_key   rotate the API admin key only (then restart the API pods)
#   seal-secrets.sh grafana_admin   new Grafana admin password (Grafana reads it at startup)
#
# Secrets (scope strict: each only decrypts under its own name and namespace):
#   shopstack/shopstack-postgres   password        PostgreSQL password for the `shopstack` role
#   shopstack/shopstack-api        database_url    connection string with that password
#                                  admin_api_key   API admin key
#   monitoring/grafana-admin       admin-user, admin-password   Grafana's admin account
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cert="$root/bootstrap/sealed-secrets/cert.pem"
out="$root/platform/secrets"
monitoring="$root/monitoring"
ns=shopstack

[[ -f "$cert" ]] || { echo "no $cert: run \`make sealing-key\` first" >&2; exit 1; }
command -v kubeseal >/dev/null || { echo "kubeseal not found (see the README's tools table)" >&2; exit 1; }

random() { openssl rand -base64 96 | LC_ALL=C tr -dc 'a-zA-Z0-9' | cut -c "1-$1"; }

# A Secret manifest on stdout. Values are alphanumeric (or a URL built from them): safe unquoted.
secret() {
  local name="$1"; shift
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n' "$name" "${secret_ns:-$ns}"
  local pair
  for pair in "$@"; do
    printf '  %s: "%s"\n' "${pair%%=*}" "${pair#*=}"
  done
}

seal() { kubeseal --cert "$cert" --scope strict --format yaml "$@"; }

header() {
  printf '# SealedSecret: encrypted, safe in Git. Written by scripts/seal-secrets.sh; to change it,\n'
  printf '# run the script again (never edit the ciphertext). Decrypted only by the cluster'"'"'s controller.\n'
}

case "${1:-}" in
  all)
    if [[ -e "$out/shopstack-postgres.yaml" && "${2:-}" != --replace ]]; then
      echo "platform/secrets/ already has this environment's Secrets. New values would change the" >&2
      echo "database password, which a running PostgreSQL doesn't pick up (the API loses its login)." >&2
      echo "To rotate the admin key: make rotate-admin-key. For a new environment (new cluster):" >&2
      echo "make seal-secrets NEW_ENVIRONMENT=1" >&2
      exit 1
    fi
    password="$(random 32)"
    { header; secret shopstack-postgres "password=$password" | seal; } >"$out/shopstack-postgres.yaml"
    { header; secret shopstack-api \
        "database_url=postgresql://shopstack:${password}@postgres:5432/shopstack" \
        "admin_api_key=$(random 40)" | seal; } >"$out/shopstack-api.yaml"
    echo "sealed   platform/secrets/shopstack-postgres.yaml, platform/secrets/shopstack-api.yaml"
    "$0" grafana_admin
    ;;
  grafana_admin)
    { header; secret_ns=monitoring secret grafana-admin "admin-user=admin" "admin-password=$(random 32)" | seal; } \
      >"$monitoring/grafana-admin.yaml"
    echo "sealed   monitoring/grafana-admin.yaml"
    ;;
  admin_api_key)
    secret shopstack-api "admin_api_key=$(random 40)" | seal --merge-into "$out/shopstack-api.yaml"
    # kubeseal rewrites the file without its comments: put the header back.
    { header; grep -v '^#' "$out/shopstack-api.yaml"; } >"$out/shopstack-api.yaml.new"
    mv "$out/shopstack-api.yaml.new" "$out/shopstack-api.yaml"
    echo "sealed   new admin_api_key into platform/secrets/shopstack-api.yaml"
    ;;
  *)
    echo "usage: $0 all [--replace] | admin_api_key | grafana_admin" >&2
    echo "(the database password can't be rotated by re-sealing alone: the role's password must change too)" >&2
    exit 2
    ;;
esac
