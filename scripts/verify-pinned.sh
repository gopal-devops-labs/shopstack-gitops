#!/usr/bin/env bash
# Check every chart and image this environment pins, before it can be merged (CI) or deployed:
#   - our charts (ghcr.io/gopal-devops-labs/charts): cosign signature from the shared chart
#     workflow, and the image the chart deploys (its appVersion, or image.tag in
#     environments/<env>/) signed by the shared image workflow;
#   - upstream charts that aren't signed: the digest must match the `chart-digest:` comment in
#     the Application file, so a re-pushed version can't change what runs;
#   - images named in smoke/: signed by the shared image workflow.
# Usage: scripts/verify-pinned.sh [environment]   (default: kind)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
env="${1:-kind}"
our_charts=ghcr.io/gopal-devops-labs/charts
sign_issuer=https://token.actions.githubusercontent.com
ci_identity='^https://github.com/gopal-devops-labs/shopstack-ci/\.github/workflows'

# Anonymous pulls: the packages are public, and a stale registry login would only get in the way.
anon="$(mktemp -d)"
trap 'rm -rf "$anon"' EXIT
echo '{}' >"$anon/config.json"
registry() { DOCKER_CONFIG="$anon" "$@"; }

verify_image() {
  local image="$1"
  registry cosign verify "$image" \
    --certificate-identity-regexp "$ci_identity/container-image\.yml@" \
    --certificate-oidc-issuer "$sign_issuer" >/dev/null 2>&1 \
    || { echo "image $image: signature NOT verified" >&2; return 1; }
  echo "verified image $image"
}

# Prints "<repoURL> <chart> <version>" for each Helm chart source in an Application file.
chart_sources() {
  awk '$1 == "-" && $2 == "repoURL:" { repo = $3 } $1 == "repoURL:" { repo = $2 }
       $1 == "chart:" { chart = $2 }
       $1 == "targetRevision:" && chart != "" { print repo, chart, $2; chart = "" }' "$1"
}

failed=0
for app in "$root/apps/$env"/*.yaml; do
  while read -r repo chart version; do
    meta="$(registry helm show chart "oci://$repo/$chart" --version "$version" 2>"$anon/err")" \
      || { echo "chart $chart $version: not found in $repo" >&2; cat "$anon/err" >&2; failed=1; continue; }
    digest="$(sed -n 's/^Digest: //p' "$anon/err")"
    if [[ "$repo" == "$our_charts" ]]; then
      if registry cosign verify "$repo/$chart@$digest" \
        --certificate-identity-regexp "$ci_identity/helm-chart\.yml@" \
        --certificate-oidc-issuer "$sign_issuer" >/dev/null 2>&1; then
        echo "verified chart $chart $version (${digest:0:19})"
      else
        echo "chart $chart $version: signature NOT verified" >&2; failed=1; continue
      fi
      values="$root/environments/$env/$chart.values.yaml"
      tag=""
      [[ -f "$values" ]] && tag="$(awk '/^image:/ { f = 1; next } /^[^ #]/ { f = 0 } f && $1 == "tag:" { print $2 }' "$values" | tr -d '"')"
      [[ -n "$tag" ]] || tag="$(sed -n 's/^appVersion: //p' <<<"$meta" | tr -d '"')"
      verify_image "ghcr.io/gopal-devops-labs/$chart:$tag" || failed=1
    else
      expected="$(sed -n 's/^# chart-digest: //p' "$app")"
      if [[ -n "$expected" && "$digest" == "$expected" ]]; then
        echo "verified chart $chart $version (digest pinned, ${digest:0:19})"
      else
        echo "chart $chart $version: digest $digest doesn't match the chart-digest comment in ${app#"$root"/}" >&2
        failed=1
      fi
    fi
  done < <(chart_sources "$app")
done

while read -r image; do
  verify_image "$image" || failed=1
done < <(grep -h -o 'ghcr.io/gopal-devops-labs/[a-z-]*:[A-Za-z0-9._-]*' "$root"/smoke/*.yaml | sort -u)

exit "$failed"
