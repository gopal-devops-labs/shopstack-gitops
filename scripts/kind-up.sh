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

# The shopstack namespace and the Sealed Secrets key (shared with the AKS environment).
"$root/scripts/cluster-prepare.sh" "kind-$cluster"

kubectl -n kube-system rollout status deployment/metrics-server --timeout=120s
kubectl get nodes
