#!/usr/bin/env bash
# evidence: An armed and fired nightly runner starts claude with a 10 minute default time limit for a command and with background tasks switched off.
# verify: fix
# mutate: scripts/luna/pipeline-cadence.sh::export BASH_DEFAULT_TIMEOUT_MS=600000
set -u
# not-shown: that Claude Code then keeps the turn, which needs real runs on a test machine, and the two live nights (https://github.com/yotamleo-org/Himmel)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12573.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
mkdir -p "$w/home" "$w/bin" "$w/vault" "$w/tmp" || fail "no scratch folders"

stub() { printf '#!/bin/sh\n%s\n' "$2" > "$w/bin/$1" && chmod +x "$w/bin/$1"; }
# shellcheck disable=SC2016
stub claude 'printf "time limit at claude: %s\n" "${BASH_DEFAULT_TIMEOUT_MS:-unset}" > "$EV_REC"
printf "background tasks off at claude: %s\n" "${CLAUDE_CODE_DISABLE_BACKGROUND_TASKS:-unset}" >> "$EV_REC"
echo PIPELINE-WORKER-DONE' || fail "no claude stand-in"
stub crontab 'echo "no crontab for scratch" >&2; exit 1' || fail "no crontab stand-in"
# shellcheck disable=SC2016
stub scratch-crontab 'if [ "$1" = -l ]; then [ -f "$EV_TAB" ] && exec cat "$EV_TAB"; echo "no crontab for scratch" >&2; exit 1; fi
exec cat > "$EV_TAB"' || fail "no scratch crontab"
stub preflight 'echo PROCEED' || fail "no preflight stand-in"
printf 'process.stdout.write(JSON.stringify({ model: "stub-model" }));\n' > "$w/route.mjs"

unset BASH_DEFAULT_TIMEOUT_MS CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
unset HIMMEL_JOBS_DIR HIMMEL_CLAUDE_TOKEN_FILE CADENCE_ALERT_STREAK_DIR
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1
export PATH="$w/bin:$PATH" EV_REC="$w/claude-saw" EV_TAB="$w/tab"
export PIPELINE_CRONTAB="$w/bin/scratch-crontab" PIPELINE_BAT_DIR="$w/runners" PIPELINE_ROUTE_MJS="$w/route.mjs"
export WORKSPACE_TRUST_CONFIG="$w/trust.json" HIMMEL_PROVENANCE_DIR="$w/provenance" HIMMEL_STATE_DIR="$w/state"
export HIMMEL_FLOW_RUNS_LEDGER="$w/flow-runs.jsonl" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_FLEET_SLOTS="$w/slots"
export CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$w/usage.json" CADENCE_USAGE_LEDGER="$w/usage.jsonl"
export CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/alert-sent"
export CADENCE_ALERT_SEND_FAILED_MARK="$w/send-failed" CADENCE_ALERT_SEND_CMD=true

echo "1. arm the nightly runners into a scratch folder, with a stand-in claude and crontab"
OSTYPE=linux-gnu bash "$repo/scripts/luna/pipeline-cadence.sh" arm --vault "$w/vault" > "$w/arm.out" 2>&1 \
    || { tail -n 3 "$w/arm.out"; fail "arm did not finish"; }
runner="$w/runners/pipeline-health.sh"
[ -f "$runner" ] || fail "no health runner was written"
grep -qF "$(printf %q "$w/bin/claude")" "$runner" || fail "the runner does not call the stand-in claude"
preflight=$(printf %q "$w/bin/preflight")
sed -E "s#(\\\\.|[^ \\\\])*usage-preflight\\.sh#$(printf '%s' "$preflight" | sed 's/[&#\\]/\\&/g')#" "$runner" > "$w/fire.sh" || fail "no runner copy"
grep -qF "$preflight" "$w/fire.sh" || fail "the usage check was not replaced"

echo "2. fire the health runner and read what claude received"
sh "$w/fire.sh" > "$w/fire.out" 2>&1
rc=$?
echo "   runner exit $rc"
[ "$rc" -eq 0 ] || fail "the runner did not finish cleanly"
[ -f "$EV_REC" ] || fail "claude was not started"
sed 's/^/   /' "$EV_REC"
grep -qx 'time limit at claude: 600000' "$EV_REC" || fail "claude did not get the 10 minute time limit"
grep -qx 'background tasks off at claude: 1' "$EV_REC" || fail "claude did not get background tasks switched off"
echo "EVIDENCE-CLAIM holds"
