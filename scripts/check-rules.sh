#!/usr/bin/env bash
# Check the alert rules (monitoring/rules.yaml) and run their unit tests (tests/alerts/) with
# promtool. The PrometheusRule's groups are extracted into a plain rules file first.
# Usage: scripts/check-rules.sh   (PROMTOOL=<command> to use another promtool, e.g. through docker)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
promtool="${PROMTOOL:-promtool}"
out="$root/tests/alerts/rules.generated.yaml"
trap 'rm -f "$out"' EXIT

# The groups are everything under `spec:`, one level less indented (no YAML library needed;
# promtool then validates the result).
grep -qx 'kind: PrometheusRule' "$root/monitoring/rules.yaml"
sed -n '/^spec:$/,$p' "$root/monitoring/rules.yaml" | sed '1d; s/^  //' >"$out"

cd "$root/tests/alerts"
# shellcheck disable=SC2086 # PROMTOOL may be a command with arguments
$promtool check rules rules.generated.yaml
# shellcheck disable=SC2086
$promtool test rules rules-test.yaml
