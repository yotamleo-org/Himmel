#!/usr/bin/env bash
# evidence: With no limit set, a Codex launch is allowed at 99% used and refused at 100%; a station setting of 99 allows 96% and one of 95 refuses it, naming the reading and the limit.
# not-shown: The real station config and a live Codex bank reading; a copy of the scripts reads a fixture config instead (https://github.com/containers/bubblewrap).
# verify: fix
# mutate: scripts/lanes/funded-max-pct.mjs::?? stationCodexPct()
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/route.mjs ] || fail "route guard missing"
work=$(mktemp -d "${TMPDIR:?}/codex-limit.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
cp -R scripts "$work/scripts" || exit 2
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"
cfg=$(node "$work/scripts/lib/policy-home.cjs" path) || exit 2
case "$cfg" in "$work"/*) ;; *) fail "settings outside the scratch home" ;; esac
mkdir -p "${cfg%/*}" || exit 2
unset LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_CACHE_TTL_SECONDS
export CODEX_USAGE_CACHE="$work/codex.json" CLAUDE_USAGE_CACHE="$work/claude.json"
export HIMMEL_ROUTE_LEDGER="$work/ledger.jsonl" HIMMEL_PROVIDER_HEALTH="$work/health.json"
launch() {
    printf '{"capturedAt":"%s","limits":[{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" > "$CODEX_USAGE_CACHE" || exit 2
    out=$(node "$work/scripts/lanes/route.mjs" verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class himmel-code --reason 'REASON: evidence of the Codex limit' 2>&1)
    rc=$?
    printf 'setting=%s used=%s rc=%s\n' "$2" "$1" "$rc"
}
setting() { printf '{"policy":{"FUNDED_MAX_PCT_CODEX":"%s"}}\n' "$1" > "$cfg" || exit 2; }
launch 99 none
[ "$rc" -eq 0 ] || fail "launch refused at 99% used with no limit set"
launch 100 none
[ "$rc" -ne 0 ] || fail "launch allowed at 100% used with no limit set"
case "$out" in *'100% used, limit 100%'*) ;; *) fail "the refusal at 100% does not state 100% used, limit 100%" ;; esac
setting 99
launch 96 99
[ "$rc" -eq 0 ] || fail "launch refused although the setting is 99"
setting 95
launch 96 95
case "$out" in *'96% used, limit 95%'*) ;; *) fail "the refusal does not state 96% used, limit 95%" ;; esac
[ "$rc" -ne 0 ] || fail "launch allowed although the setting is 95"
echo 'EVIDENCE-CLAIM holds'
