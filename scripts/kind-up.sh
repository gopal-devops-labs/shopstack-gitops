#!/usr/bin/env bash
# Create the ShopStack lab cluster, up to the point where Argo CD can take over:
# the 3-node kind cluster, metrics-server, the shopstack namespace and the Sealed
# Secrets key (kept outside Git; `make sealing-key` creates it once). Everything
# else, Secrets included, is deployed by Argo CD from this repo: `make argocd-up`.
# Safe to re-run.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cluster=shopstack

# metrics-server for the HPA, pinned and checksum-verified.
ms_version=v0.9.1
ms_sha256=3c7f57cdbee0f57fb0259a150e8f6d6cb4f29d72d1aa5dce8803151dd6d4c2a1

if grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
  echo "cluster '$cluster' exists"
else
  kind create cluster --config "$root/clusters/kind/cluster.yaml" --wait 120s
fi
kubectl config use-context "kind-$cluster" >/dev/null

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/metrics-server.yaml" \
  "https://github.com/kubernetes-sigs/metrics-server/releases/download/${ms_version}/components.yaml"
echo "${ms_sha256}  $tmp/metrics-server.yaml" | shasum -a 256 -c --quiet
# kind's kubelets use self-signed serving certificates, so metrics-server skips
# verifying them (lab only). Added to the manifest, so re-runs change nothing.
sed 's/^\( *\)- --metric-resolution=15s$/&\
\1- --kubelet-insecure-tls/' "$tmp/metrics-server.yaml" >"$tmp/metrics-server-kind.yaml"
grep -q -- '--kubelet-insecure-tls' "$tmp/metrics-server-kind.yaml"
kubectl apply -f "$tmp/metrics-server-kind.yaml" >/dev/null
echo "applied  metrics-server ${ms_version}"

kubectl apply -f "$root/platform/namespace.yaml" >/dev/null

# The Sealed Secrets key, before the controller starts, so the SealedSecrets in Git decrypt here.
# The private key goes from its file into the cluster through a pipe; it's never printed.
key_dir="${SEALING_KEY_DIR:-$HOME/.config/shopstack}"
[[ -f "$key_dir/sealed-secrets.key" ]] || { echo "no sealing key in $key_dir: run \`make sealing-key\`" >&2; exit 1; }
cmp -s "$key_dir/sealed-secrets.crt" "$root/bootstrap/sealed-secrets/cert.pem" \
  || { echo "bootstrap/sealed-secrets/cert.pem doesn't match the key in $key_dir" >&2; exit 1; }
kubectl apply -f "$root/bootstrap/sealed-secrets/namespace.yaml" >/dev/null
kubectl -n sealed-secrets create secret tls sealing-key \
  --cert="$key_dir/sealed-secrets.crt" --key="$key_dir/sealed-secrets.key" --dry-run=client -o yaml \
  | kubectl label --local -f - -o yaml sealedsecrets.bitnami.com/sealed-secrets-key=active \
  | kubectl apply -f - >/dev/null
echo "loaded   sealing key into sealed-secrets/sealing-key"

kubectl -n kube-system rollout status deployment/metrics-server --timeout=120s
kubectl get nodes
