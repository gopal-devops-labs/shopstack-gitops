#!/usr/bin/env bash
# Deploy ShopStack to the kind lab cluster with Helm: the API first (its
# migration hook runs before the new pods start), then web. Argo CD will take
# over this order with sync waves.
#
# This environment pins the chart versions it runs (below). Charts and images
# come from GHCR, published and signed by the service teams' pipelines, and both
# signatures are verified with cosign before anything is installed.
#
# Overrides (environment variables):
#   API_CHART_VERSION / WEB_CHART_VERSION   another published chart version
#   API_VERSION / WEB_VERSION               another image tag than the chart's appVersion
#   API_CHART_DIR / WEB_CHART_DIR           an unpublished chart from a local checkout
#                                           (testing a chart change before release)
#   IMAGES=local                            shopstack-api:local / shopstack-web:local,
#                                           loaded into kind (unsigned, development only)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ns=shopstack
oci=oci://ghcr.io/gopal-devops-labs/charts
images="${IMAGES:-ghcr}"

# Chart versions this environment runs.
api_chart_version="${API_CHART_VERSION:-0.2.1}"
web_chart_version="${WEB_CHART_VERSION:-0.1.4}"

sign_issuer=https://token.actions.githubusercontent.com
ci_identity='^https://github.com/gopal-devops-labs/shopstack-ci/\.github/workflows'

# The charts and images are public: pull and verify anonymously, so stale
# registry logins on this machine can't get in the way.
anon="$(mktemp -d)"
trap 'rm -rf "$anon"' EXIT
echo '{}' >"$anon/config.json"
registry() { DOCKER_CONFIG="$anon" "$@"; }

verify() {
  local release="$1" chart_version="$2" image_tag="$3" meta digest
  meta="$(registry helm show chart "$oci/$release" --version "$chart_version" 2>"$anon/err")" \
    || { echo "chart $release $chart_version: not found in $oci" >&2; cat "$anon/err" >&2; exit 1; }
  digest="$(sed -n 's/^Digest: //p' "$anon/err")"
  [[ -n "$image_tag" ]] || image_tag="$(sed -n 's/^appVersion: //p' <<<"$meta" | tr -d '"')"
  registry cosign verify "ghcr.io/gopal-devops-labs/charts/$release@$digest" \
    --certificate-identity-regexp "$ci_identity/helm-chart\.yml@" \
    --certificate-oidc-issuer "$sign_issuer" >/dev/null 2>&1 \
    || { echo "chart $release $chart_version: signature NOT verified" >&2; exit 1; }
  registry cosign verify "ghcr.io/gopal-devops-labs/$release:$image_tag" \
    --certificate-identity-regexp "$ci_identity/container-image\.yml@" \
    --certificate-oidc-issuer "$sign_issuer" >/dev/null 2>&1 \
    || { echo "image $release:$image_tag: signature NOT verified" >&2; exit 1; }
  echo "verified chart $release $chart_version (${digest:0:19}) and image $release:$image_tag"
}

kubectl config use-context kind-shopstack >/dev/null

deploy() {
  local release="$1" chart_dir="$2" chart_version="$3" image_tag="$4"
  local -a args=(upgrade --install "$release" --namespace "$ns"
    --values "$root/environments/kind/$release.values.yaml"
    --wait --rollback-on-failure --timeout 5m)
  if [[ -n "$chart_dir" ]]; then
    args+=("$chart_dir")
  else
    verify "$release" "$chart_version" "$image_tag"
    args+=("$oci/$release" --version "$chart_version")
  fi
  if [[ "$images" == local ]]; then
    kind load docker-image "$release:local" --name shopstack >/dev/null
    args+=(--set image.repository="$release" --set image.tag=local --set image.pullPolicy=Never)
  elif [[ -n "$image_tag" ]]; then
    args+=(--set image.tag="$image_tag")
  fi
  echo "deploying $release (chart ${chart_dir:-$chart_version}, images $images)"
  registry helm "${args[@]}"
}

deploy shopstack-api "${API_CHART_DIR:-}" "$api_chart_version" "${API_VERSION:-}"
deploy shopstack-web "${WEB_CHART_DIR:-}" "$web_chart_version" "${WEB_VERSION:-}"
helm --namespace "$ns" list
