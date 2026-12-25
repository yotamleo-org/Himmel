#!/usr/bin/env bash
# evidence: A Codex launch at 96% used is allowed when the station setting is 100 and refused with the reading and the limit when it is 95.
# not-shown: The real station config and a live Codex bank reading; a copy of the scripts reads a fixture config instead (https://github.com/containers/bubblewrap).
# verify: fix
# mutate: scripts/lanes/funded-max-pct.mjs::?? stationCodexPct()
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/route.mjs ] || fail "route guard missing"
work=$(mktemp -d "${TMPDIR:?}/codex-limit.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
cp -R scripts "$work/scripts" || exit 2
printf '%s\n' "exports.policyConfigPath = () => '$work/config.json';" > "$work/scripts/lib/policy-home.cjs" || exit 2
unset LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_CACHE_TTL_SECONDS
export HOME="$work" CODEX_USAGE_CACHE="$work/codex.json" CLAUDE_USAGE_CACHE="$work/claude.json"
export HIMMEL_ROUTE_LEDGER="$work/ledger.jsonl" HIMMEL_PROVIDER_HEALTH="$work/health.json"
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
later=2099-01-01T00:00:00Z
printf '{"capturedAt":"%s","limits":[{"usedPercent":96,"windowDurationMins":10080,"resetsAt":"%s"}]}\n' "$now" "$later" > "$CODEX_USAGE_CACHE" || exit 2
check() {
    printf '{"policy":{"FUNDED_MAX_PCT_CODEX":"%s"}}\n' "$1" > "$work/config.json" || exit 2
    out=$(node "$work/scripts/lanes/route.mjs" verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class himmel-code --reason 'REASON: evidence of the station limit' 2>&1)
    rc=$?
    printf 'setting=%s used=96 rc=%s\n' "$1" "$rc"
}
check 100
[ "$rc" -eq 0 ] || fail "launch refused although the setting is 100"
check 95
case "$out" in *'96% used, limit 95%'*) ;; *) fail "the refusal does not state 96% used, limit 95%" ;; esac
[ "$rc" -ne 0 ] || fail "launch allowed although the setting is 95"
echo 'EVIDENCE-CLAIM holds'
