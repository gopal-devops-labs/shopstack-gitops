#!/usr/bin/env bash
# Install Argo CD on an environment's cluster and hand the cluster over to Git:
#   1. Argo CD from the pinned chart (digest checked: the upstream chart isn't signed);
#   2. a read-only deploy key for this repo, from a file outside the repo (never in Git);
#   3. the AppProjects, then the environment's root Application (clusters/<env>/root.yaml).
#      From then on Argo CD deploys apps/<env>/.
# Idempotent: run it again after changing bootstrap/.
#
# Usage: scripts/argocd-up.sh [kind|aks]   (default: kind; the kubectl context is <env>-shopstack)
# Settings (environment variables):
#   ARGOCD_REPO_KEY   private half of the deploy key (default ~/.ssh/shopstack-gitops-argocd)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
chart_version=10.20.12
chart_digest=sha256:d81b7d4997dc4ba6526d14188198abf5de300faf5d86d5f8e627a071fee1482b
chart=oci://ghcr.io/argoproj/argo-helm/argo-cd
repo_url=git@github.com:gopal-devops-labs/shopstack-gitops.git
key="${ARGOCD_REPO_KEY:-$HOME/.ssh/shopstack-gitops-argocd}"
env="${1:-kind}"
[[ -f "$root/clusters/$env/root.yaml" ]] || { echo "unknown environment $env (no clusters/$env/root.yaml)" >&2; exit 1; }

[[ -r "$key" ]] || { echo "deploy key $key not found (README: \"Run it\")" >&2; exit 1; }
kubectl config use-context "$env-shopstack" >/dev/null

anon="$(mktemp -d)"
trap 'rm -rf "$anon"' EXIT
echo '{}' >"$anon/config.json"

DOCKER_CONFIG="$anon" helm show chart "$chart" --version "$chart_version" >/dev/null 2>"$anon/err" \
  || { cat "$anon/err" >&2; exit 1; }
digest="$(sed -n 's/^Digest: //p' "$anon/err")"
[[ "$digest" == "$chart_digest" ]] \
  || { echo "argo-cd chart $chart_version: digest $digest, expected $chart_digest" >&2; exit 1; }
echo "verified chart argo-cd $chart_version (digest pinned, ${digest:0:19})"

kubectl apply -f "$root/bootstrap/namespace.yaml" >/dev/null
DOCKER_CONFIG="$anon" helm upgrade --install argocd "$chart" --version "$chart_version" \
  --namespace argocd --values "$root/bootstrap/argocd/values.yaml" --wait --timeout 5m >/dev/null
echo "installed argo-cd $chart_version"

# The key goes from the file straight into the cluster, never to the terminal or the repo.
kubectl -n argocd create secret generic repo-shopstack-gitops \
  --from-literal=type=git --from-literal=url="$repo_url" --from-file=sshPrivateKey="$key" \
  --dry-run=client -o yaml \
  | kubectl label --local -f - -o yaml argocd.argoproj.io/secret-type=repository \
  | kubectl apply -f - >/dev/null
echo "repository credential: read-only deploy key"

kubectl apply -f "$root/bootstrap/projects.yaml" >/dev/null
kubectl apply -f "$root/clusters/$env/root.yaml" >/dev/null
echo "applied AppProjects and the root Application; Argo CD now syncs apps/$env/"
echo "watch: kubectl -n argocd get applications -w   (or make argocd-ui)"
