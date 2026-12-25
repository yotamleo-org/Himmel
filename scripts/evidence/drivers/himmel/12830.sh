#!/usr/bin/env bash
# evidence: With no limit set, a Codex launch is allowed at 98% of the weekly window and refused at 99%.
# not-shown: A live Codex bank reading; a fixture reading stands in for it (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/lanes/funded-max-pct.mjs::export const DEFAULT_FUNDED_MAX_PCT = 99;
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/route.mjs ] || fail "route guard missing"
work=$(mktemp -d "${TMPDIR:?}/codex-limit.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
unset LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_CACHE_TTL_SECONDS
export HOME="$work" CODEX_USAGE_CACHE="$work/codex.json" CLAUDE_USAGE_CACHE="$work/claude.json"
export HIMMEL_ROUTE_LEDGER="$work/ledger.jsonl" HIMMEL_PROVIDER_HEALTH="$work/health.json"
check() {
    printf '{"capturedAt":"%s","limits":[{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" > "$CODEX_USAGE_CACHE" || exit 2
    out=$(node scripts/lanes/route.mjs verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class himmel-code --reason 'REASON: evidence of the default limit' 2>&1)
    rc=$?
    printf 'used=%s rc=%s\n' "$1" "$rc"
}
check 98
[ "$rc" -eq 0 ] || fail "launch refused at 98% used"
check 99
[ "$rc" -ne 0 ] || fail "launch allowed at 99% used"
case "$out" in *'bank is spent'*) ;; *) fail "the refusal at 99% is not the spent bank" ;; esac
echo 'EVIDENCE-CLAIM holds'
