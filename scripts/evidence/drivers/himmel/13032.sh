#!/usr/bin/env bash
# evidence: The quota probe table bounds every provider utilization to 0..100 and gives every probe a timeout, so a reading outside the bounds is refused rather than stored.
# not-shown: The Go tests of the probe and attrib packages (scripts/himmel/test-quota-attrib-probe.sh needs a Go toolchain the sandbox lacks) and every live provider.
# mutate: controlplane/internal/quota/probe/providers.json::"utilization_max": 100,
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Quota probe fixture setup failed' >&2; exit 2; }

table=controlplane/internal/quota/probe/providers.json
for f in "$table" controlplane/go.mod controlplane/internal/quota/probe/config.go controlplane/internal/quota/probe/observe.go controlplane/internal/quota/attrib/attrib.go; do
    [ -f "$f" ] || fail "no quota probe package file $f at this ref"
done
command -v jq > /dev/null 2>&1 || setup_error

echo "the embedded probe table, read with jq"
jq -e . "$table" > /dev/null 2>&1 || fail "providers.json is not valid JSON"

lo="$(jq -r '.utilization_min // "absent"' "$table")"
hi="$(jq -r '.utilization_max // "absent"' "$table")"
echo "   utilization bounds: [$lo, $hi]"
[ "$lo" = 0 ] || fail "utilization_min is $lo, not 0"
[ "$hi" = 100 ] || fail "utilization_max is $hi, not 100"

bad="$(jq -r '[.providers | to_entries[] | select((.value.timeout_ms | type) != "number" or .value.timeout_ms < 1 or .value.timeout_ms > 60000) | .key] | join(",")' "$table")"
[ -z "$bad" ] || fail "providers without a timeout in 1..60000: $bad"
count="$(jq -r '.providers | length' "$table")"
echo "   providers: $count, each with a timeout"
[ "$count" -ge 5 ] || fail "fewer than 5 providers"

for id in claude-statusline claude-usage codex openrouter gemini; do
    jq -e --arg id "$id" '.providers[$id].bank | type == "string" and length > 0' "$table" > /dev/null 2>&1 || fail "provider $id has no bank"
done

echo "EVIDENCE-CLAIM holds"
