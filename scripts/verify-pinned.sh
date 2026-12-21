#!/usr/bin/env bash
# Check every chart and image this environment pins, before it can be merged (CI) or deployed:
#   - our charts (ghcr.io/gopal-devops-labs/charts): cosign signature from the shared chart
#     workflow, and the image the chart deploys (its appVersion, or image.tag in
#     environments/<env>/) signed by the shared image workflow;
#   - upstream charts that aren't signed: the digest must match the `chart-digest:` comment in
#     the Application file, so a re-pushed version can't change what runs (OCI registries and
#     HTTPS Helm repositories alike);
#   - upstream controller images listed in `verify-image:` comments in the Application files,
#     against their projects' own signing identities (keyless or a published public key);
#   - images named in smoke/: signed by the shared image workflow.
# Usage: scripts/verify-pinned.sh [environment]   (default: kind)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
env="${1:-kind}"
our_charts=ghcr.io/gopal-devops-labs/charts
sign_issuer=https://token.actions.githubusercontent.com
# Signed only by a released version (vN tag) of the shared workflows, never a branch. The admission
# policy (platform/policies/signed-images.yaml) requires the same identity for images.
ci_identity='^https://github\.com/gopal-devops-labs/shopstack-ci/\.github/workflows'
release_ref='@refs/tags/v[0-9]+$'

# Anonymous pulls: the packages are public, and a stale registry login would only get in the way.
# Helm also gets an empty repository list and cache, so the caller's Helm setup doesn't matter.
anon="$(mktemp -d)"
trap 'rm -rf "$anon"' EXIT
echo '{}' >"$anon/config.json"
registry() {
  DOCKER_CONFIG="$anon" HELM_REPOSITORY_CONFIG="$anon/repositories.yaml" \
    HELM_REPOSITORY_CACHE="$anon/helm-cache" "$@"
}

verify_image() {
  local image="$1"
  # A release build: called by the service's `release` workflow, not `ci` on main (same as the policy).
  registry cosign verify "$image" \
    --certificate-identity-regexp "$ci_identity/container-image\.yml$release_ref" \
    --certificate-github-workflow-name release \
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
    if [[ "$repo" == https://* ]]; then
      # A classic Helm repository: the digest is the package file's SHA-256.
      rm -f "$anon"/*.tgz
      registry helm pull "$chart" --repo "$repo" --version "$version" -d "$anon" 2>"$anon/err" \
        || { echo "chart $chart $version: not found in $repo" >&2; cat "$anon/err" >&2; failed=1; continue; }
      digest="sha256:$(shasum -a 256 "$anon/$chart-$version.tgz" | cut -d' ' -f1)"
    else
      meta="$(registry helm show chart "oci://$repo/$chart" --version "$version" 2>"$anon/err")" \
        || { echo "chart $chart $version: not found in $repo" >&2; cat "$anon/err" >&2; failed=1; continue; }
      digest="$(sed -n 's/^Digest: //p' "$anon/err")"
    fi
    if [[ "$repo" == "$our_charts" ]]; then
      if registry cosign verify "$repo/$chart@$digest" \
        --certificate-identity-regexp "$ci_identity/helm-chart\.yml$release_ref" \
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

  # verify-image: <image> keyless <identity regexp> <signature repository> [OIDC issuer]
  # verify-image: <image> key <public key file, from the repo root> <signature repository>
  # A signature repository of "-" means the signatures are stored next to the image.
  while read -r image mode who sigrepo issuer; do
    sigenv=()
    [[ "$sigrepo" != - ]] && sigenv=(env "COSIGN_REPOSITORY=$sigrepo")
    if [[ "$mode" == keyless ]]; then
      ok() { registry ${sigenv[@]+"${sigenv[@]}"} cosign verify "$image" \
        --certificate-identity-regexp "$who" --certificate-oidc-issuer "${issuer:-$sign_issuer}" >/dev/null 2>&1; }
    else
      ok() { registry ${sigenv[@]+"${sigenv[@]}"} cosign verify "$image" --key "$root/$who" >/dev/null 2>&1; }
    fi
    if ok; then echo "verified image $image (upstream)"; else echo "image $image: signature NOT verified" >&2; failed=1; fi
  done < <(sed -n 's/^# verify-image: //p' "$app")
done

while read -r image; do
  verify_image "$image" || failed=1
done < <(grep -h -o 'ghcr.io/gopal-devops-labs/[a-z-]*:[A-Za-z0-9._-]*' "$root"/smoke/*.yaml "$root"/monitoring/*.yaml | sort -u)

exit "$failed"
