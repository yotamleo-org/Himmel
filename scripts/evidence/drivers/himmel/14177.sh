#!/usr/bin/env bash
# evidence: With no limit set, the limit module gives each of its four banks a limit of 100%, and the Codex launch guard and the resume slot allow a week at 99% used and stop it at 100%.
# not-shown: The real station config and a live bank reading; a copy of the scripts reads fixtures instead (https://github.com/containers/bubblewrap).
# verify: fix
# mutate: scripts/lanes/funded-max-pct.mjs::export const DEFAULT_FUNDED_MAX_PCT = 100;
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/route.mjs ] || fail "route guard missing"
work=$(mktemp -d "${TMPDIR:?}/weekly-limit.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
cp -R scripts "$work/scripts" || exit 2
printf '%s\n' "exports.policyConfigPath = () => '$work/config.json';" > "$work/scripts/lib/policy-home.cjs" || exit 2
printf '%s\n' '{"policy":{}}' > "$work/config.json" || exit 2
unset LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_CACHE_TTL_SECONDS RESUME_SLOT_THRESHOLD
export HOME="$work" CODEX_USAGE_CACHE="$work/codex.json" CLAUDE_USAGE_CACHE="$work/claude.json"
export HIMMEL_ROUTE_LEDGER="$work/ledger.jsonl" HIMMEL_PROVIDER_HEALTH="$work/health.json"

limits=$(node -e "import('$work/scripts/lanes/funded-max-pct.mjs').then((m) => console.log(['codex', 'claude', 'antigravity-gemini', 'antigravity-third-party'].map((b) => b + ' ' + m.fundedMaxPctForBank(b, {})).join(', ')))" 2>&1) || fail "the limit module does not load"
echo "limits: $limits"
[ "$limits" = 'codex 100, claude 100, antigravity-gemini 100, antigravity-third-party 100' ] || fail "a bank does not default to 100"

launch() {
    printf '{"capturedAt":"%s","limits":[{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" > "$CODEX_USAGE_CACHE" || exit 2
    out=$(node "$work/scripts/lanes/route.mjs" verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class himmel-code --reason 'REASON: evidence of the weekly limit' 2>&1)
    rc=$?
    printf 'codex launch used=%s rc=%s\n' "$1" "$rc"
}
launch 99
[ "$rc" -eq 0 ] || fail "Codex launch refused at 99% used"
launch 100
[ "$rc" -ne 0 ] || fail "Codex launch allowed at 100% used"
case "$out" in *'100% used, limit 100%'*) ;; *) fail "the refusal does not state 100% used, limit 100%" ;; esac

printf '%s' '{"oauthAccount":{"accountUuid":"uuid-evidence"}}' > "$work/.claude.json" || exit 2
. "$work/scripts/lib/usage-cache-identity.sh"
acct=$(current_account_hash)
slot() {
    printf '{"five_hour":{"utilization":10,"resets_at":"2099-01-01T00:00:00Z"},"seven_day":{"utilization":%s,"resets_at":"2099-01-02T00:00:00Z"},"account":"%s"}' "$1" "$acct" > "$work/slot.json" || exit 2
    out=$(bash "$work/scripts/handover/resume-slot.sh" --cache "$work/slot.json" --max-age 0 --emit reason 2>&1)
    rc=$?
    echo "resume slot week=$1 rc=$rc: $out"
    [ "$rc" -eq 0 ] || fail "the resume slot exits $rc on a $1% week"
}
slot 99
case "$out" in *'bank free'*) ;; *) fail "the resume slot does not leave a 99% week free" ;; esac
slot 100
case "$out" in *'wait for seven-day reset'*) ;; *) fail "the resume slot does not wait on a 100% week" ;; esac
echo 'EVIDENCE-CLAIM holds'
