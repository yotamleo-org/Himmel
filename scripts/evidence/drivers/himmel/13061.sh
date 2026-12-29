#!/usr/bin/env bash
# evidence: an API lane call with its prompt on stdin keeps its scratch directory: both timer subshells are ended with SIGKILL, so neither can run the launcher's exit cleanup
# verify: fix
# mutate: scripts/api-lane/claude-api.sh::[ -z "${1:-}" ] || { kill -KILL "$1" && wait "$1"; } 2>/dev/null
# billed-exempt: hermetic Check 25 driver; claude-api.sh runs a stub claude from its scratch dir, so no billed call is made
set -u
# not-shown: the real race, which needs thousands of launches on bash 5.2 (https://www.gnu.org/software/bash/manual/bash.html#Signals); this driver plays its effect through a kill shim

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || fail "no checkout"
script="$PWD/scripts/api-lane/claude-api.sh"
[ -f "$script" ] || fail "no claude-api.sh in the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-13061.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT

now="$(date +%s)"
fx="fixture-or-value-$$"
cat >"$w/config.json" <<EOF
{"version":1,"ledger_path":"$w/ledger.json","accounts":{"A":{"organization_id":"org-a","cycle_id":"cycle-a","cap_usd":"1.00","key_id":"key-a","reset_at":"2099-01-01T00:00:00Z"}}}
EOF
cat >"$w/snapshot.json" <<EOF
{"version":1,"accounts":{"A":{"organization_id":"org-a","cycle_id":"cycle-a","grant_usd":"2.00","remaining_usd":"2.00","reconciled_spent_usd":"0","starts_at":$((now - 1000)),"expires_at":$((now + 3600)),"observed_at":$now,"source":"operator-console-snapshot","exclusive_org":true,"discrepancy":false}}}
EOF
cat >"$w/claude" <<'STUB'
#!/bin/bash
cat >"$STUB_STDIN"
printf '{"type":"result","is_error":false,"total_cost_usd":0.012345,"result":"hi"}'
STUB
printf '#!/bin/bash\nexit 0\n' >"$w/ps"
cat >"$w/kill-shim.sh" <<'SHIM'
kill() {
  local p
  for p in "$@"; do
    [ -n "$p" ] || continue
    if [ "$p" = "${READ_WD:-}" ] || [ "$p" = "${WATCHDOG_PID:-}" ]; then
      echo "$1" >>"$KILL_LOG"
      [ "$1" = -KILL ] || [ -z "${SCRATCH_CWD:-}" ] || rm -rf -- "$SCRATCH_CWD"
    fi
  done
  builtin kill "$@"
}
SHIM
chmod +x "$w/claude" "$w/ps"
: >"$w/kills.log"

printf 'the prompt\n' | env -i PATH="$w:$PATH" HOME="$w" TMPDIR="$w" \
    BASH_ENV="$w/kill-shim.sh" KILL_LOG="$w/kills.log" STUB_STDIN="$w/stdin.seen" \
    HIMMEL_API_CREDIT_CONFIG="$w/config.json" HIMMEL_API_CREDIT_SNAPSHOT="$w/snapshot.json" \
    HIMMEL_API_CREDIT_STATE="$w/ledger.json" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_KEY_ID=key-a \
    ANTHROPIC_API_KEY="$fx" HIMMEL_API_CLAUDE_BIN="$w/claude" HIMMEL_API_JOB_ID=job-ev \
    HIMMEL_FLEET_CAP=4 HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$w/slots" FLEET_PS_CMD="$w/ps" FLEET_PROC="$w" \
    CADENCE_USAGE_LEDGER="$w/bank-ledger" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$w/native.json" \
    HIMMEL_API_FALLBACK=off HIMMEL_API_ALERT_CMD="$w/ps" HIMMEL_API_ALERT_DIR="$w/alerts" \
    bash "$script" -p --model claude-haiku-5-5 --permission-mode plan --max-budget-usd 0.10 >"$w/out" 2>"$w/err"
rc=$?
signals="$(tr '\n' ' ' <"$w/kills.log")"
echo "launcher exit $rc; signals sent to its two timer subshells: ${signals:-none}"
grep -o 'line [0-9]*: cd: .*claude-api-cwd.*' "$w/err" | sed 's|cd: .*/claude-api-cwd|cd: claude-api-cwd|'

[ "$rc" = 0 ] || fail "the call failed"
[ "$(cat "$w/stdin.seen" 2>/dev/null)" = "the prompt" ] || fail "the call did not get the prompt"
[ "$signals" = "-KILL -KILL " ] || fail "a timer subshell was not ended with SIGKILL"
echo "EVIDENCE-CLAIM holds"
