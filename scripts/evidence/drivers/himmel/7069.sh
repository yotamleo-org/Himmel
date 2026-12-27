#!/usr/bin/env bash
# evidence: an API call that fails or is stopped books what its own transcript cost instead of 0: a failed call with no reported cost settles at its transcript price, a call stopped by TERM writes a launch row with stop_reason signal and that price, and a call that ends well with no cost keeps its full reservation while its row shows the price.
# not-shown: a live paid call to https://api.anthropic.com (a stub claude writes the transcripts), proof jobs and the late reprice (rows C21 and L1 of the suites)
# verify: fix
# billed-exempt: hermetic Check 25 driver; a stub claude writes fixture transcripts; no request reaches https://api.anthropic.com
# mutate: scripts/api-lane/claude-api.sh::elif [ -n "$TR_USD" ]; then cap_cost "$TR_USD"
set -u

launcher="$PWD/scripts/api-lane/claude-api.sh"
[ -f "$launcher" ] || { echo "EVIDENCE-CLAIM fails: the launcher is absent"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-7069.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/hm" "$w/state" || { echo "setup: no scratch directories"; exit 2; }

now="$(date +%s)"
cat >"$w/config.json" <<JSON
{"version":1,"ledger_path":"$w/state/ledger.json","accounts":{
"A":{"organization_id":"org-a","cycle_id":"cycle-a","cap_usd":"1.00","key_id":"key-a","reset_at":"2099-01-01T00:00:00Z"},
"B":{"organization_id":"org-b","cycle_id":"cycle-b","cap_usd":"2.00","key_id":"key-b","reset_at":"2099-01-01T00:00:00Z"}}}
JSON
snap_row() { printf '"%s":{"organization_id":"org-%s","cycle_id":"cycle-%s","grant_usd":"2.00","remaining_usd":"2.00","reconciled_spent_usd":"0","starts_at":%s,"expires_at":%s,"observed_at":%s,"source":"operator-console-snapshot","exclusive_org":true,"discrepancy":false}' \
    "$1" "$2" "$2" "$((now - 1000))" "$((now + 3600))" "$now"; }
printf '{"version":1,"accounts":{%s,%s}}\n' "$(snap_row A a)" "$(snap_row B b)" >"$w/snapshot.json"

cat >"$w/claude" <<'STUB'
#!/bin/bash
sid=""; prev=""
for a in "$@"; do [ "$prev" = --session-id ] && sid="$a"; prev="$a"; done
if [ -n "$sid" ]; then
    d="$HOME/.claude/projects/stub"
    mkdir -p "$d"
    printf '{"type":"assistant","timestamp":"%s","requestId":"req-1","message":{"id":"msg-1","model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":18500}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" >"$d/$sid.jsonl"
fi
while [ -e "${STUB_HOLD:-/nonexistent}" ]; do sleep 0.05; done
exit "${STUB_RC:-1}"
STUB
printf '#!/bin/bash\nexit 0\n' >"$w/ps"
printf '#!/bin/bash\nexit 0\n' >"$w/alert"
chmod 700 "$w/claude" "$w/ps" "$w/alert"
printf '{"five_hour":{"utilization":100},"seven_day":{"utilization":100}}\n' >"$w/native-cache.json"

ledger_env=(
    HOME="$w/hm" TMPDIR="$w" PATH="$PATH"
    HIMMEL_API_CREDIT_CONFIG="$w/config.json" HIMMEL_API_CREDIT_SNAPSHOT="$w/snapshot.json" HIMMEL_API_CREDIT_STATE="$w/state/ledger.json"
)
cred=dummy-value
call_env=(
    "${ledger_env[@]}"
    HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_KEY_ID=key-a ANTHROPIC_API_KEY="$cred"
    HIMMEL_API_CLAUDE_BIN="$w/claude" HIMMEL_FLEET_CAP=4 HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$w/slots"
    FLEET_PS_CMD="$w/ps" FLEET_PROC="$w" CADENCE_USAGE_LEDGER="$w/bank-ledger" CADENCE_USAGE_SKIP_REFRESH=1
    CADENCE_USAGE_CACHE="$w/native-cache.json" HIMMEL_API_FALLBACK=off HIMMEL_API_ALERT_CMD="$w/alert" HIMMEL_API_ALERT_DIR="$w/alerts"
)
args=(-p 'say hi' --model claude-haiku-5-5 --permission-mode plan --max-budget-usd 1.00)

last_row() { tail -n 1 "$w/state/launches.jsonl" 2>/dev/null; }
ledger_job() { jq -r --arg id "$1" ".accounts.A.jobs[\$id].$2" "$w/state/ledger.json" 2>/dev/null; }
transcripts() { find "$w/hm/.claude/projects" -name '*.jsonl' 2>/dev/null | wc -l; }
bad=""
expect() {
    echo "   $1: $3 (want $2)"
    [ "$2" = "$3" ] || bad="$bad [$1]"
}

echo "1. a failed call with no reported cost"
env -i "${call_env[@]}" HIMMEL_API_JOB_ID=ev-fail STUB_RC=1 bash "$launcher" "${args[@]}" >/dev/null 2>&1
expect "stop_reason" error "$(last_row | jq -r '.stop_reason')"
expect "cost_source" transcript "$(last_row | jq -r '.cost_source')"
expect "settled usd" 0.370000 "$(ledger_job ev-fail actual_usd)"
expect "discrepancy" false "$(jq -r '.accounts.A.discrepancy' "$w/state/ledger.json" 2>/dev/null)"

echo "2. a call stopped by TERM mid-run"
: >"$w/hold"
env -i "${call_env[@]}" HIMMEL_API_JOB_ID=ev-term STUB_HOLD="$w/hold" bash "$launcher" "${args[@]}" >/dev/null 2>&1 &
pid=$!
i=0
while [ "$(transcripts)" -lt 2 ] && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
done
kill -TERM "$pid" 2>/dev/null
wait "$pid" 2>/dev/null
rc=$?
rm -f "$w/hold"
expect "exit" 143 "$rc"
expect "stop_reason" signal "$(last_row | jq -r '.stop_reason')"
expect "cost_source" transcript "$(last_row | jq -r '.cost_source')"
expect "settled usd" 0.370000 "$(ledger_job ev-term actual_usd)"

echo "3. a call that ends well but reports no cost"
env -i "${call_env[@]}" HIMMEL_API_JOB_ID=ev-none STUB_RC=0 bash "$launcher" "${args[@]}" >/dev/null 2>&1
expect "stop_reason" no-cost "$(last_row | jq -r '.stop_reason')"
expect "row cost" 0.370000 "$(last_row | jq -r '.cost_usd')"
expect "ledger status" unknown "$(ledger_job ev-none status)"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong result for$bad"
exit 1
