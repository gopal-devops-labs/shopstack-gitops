#!/usr/bin/env bash
# Prepare a new cluster (any environment) for Argo CD: the shopstack namespace and the Sealed
# Secrets key, loaded before the controller starts so the SealedSecrets in Git decrypt there.
# The private key goes from its file into the cluster through a pipe; it's never printed.
# Called by kind-up.sh and `make aks-up`. Safe to re-run.
#
# Usage: scripts/cluster-prepare.sh <kubectl context>
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
context="${1:?usage: $0 <kubectl context>}"
k() { kubectl --context "$context" "$@"; }

k apply -f "$root/platform/namespace.yaml" >/dev/null

key_dir="${SEALING_KEY_DIR:-$HOME/.config/shopstack}"
[[ -f "$key_dir/sealed-secrets.key" ]] || { echo "no sealing key in $key_dir: run \`make sealing-key\`" >&2; exit 1; }
cmp -s "$key_dir/sealed-secrets.crt" "$root/bootstrap/sealed-secrets/cert.pem" \
  || { echo "bootstrap/sealed-secrets/cert.pem doesn't match the key in $key_dir" >&2; exit 1; }
k apply -f "$root/bootstrap/sealed-secrets/namespace.yaml" >/dev/null
k -n sealed-secrets create secret tls sealing-key \
  --cert="$key_dir/sealed-secrets.crt" --key="$key_dir/sealed-secrets.key" --dry-run=client -o yaml \
  | kubectl label --local -f - -o yaml sealedsecrets.bitnami.com/sealed-secrets-key=active \
  | k apply -f - >/dev/null
echo "loaded   sealing key into sealed-secrets/sealing-key ($context)"
