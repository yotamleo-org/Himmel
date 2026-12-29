#!/usr/bin/env bash
# test-arm-resume-cron.sh — crontab entry: a defined, runnable
# execution shape on a TTY-less scheduler.
#
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-cron.XXXXXX") || {
    echo "ERR test-arm-resume-cron: mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$TMP"' EXIT
SCHED_REAL_PATH=":$PATH:"
[ -z "${HIMMEL_SUITE_SHIM_DIR:-}" ] || SCHED_REAL_PATH="${SCHED_REAL_PATH//":$HIMMEL_SUITE_SHIM_DIR:"/:}"
SCHED_REAL_PATH="${SCHED_REAL_PATH#:}"
SCHED_REAL_PATH="${SCHED_REAL_PATH%:}"
CRONTAB_SNAPSHOT_BEFORE=$(PATH="$SCHED_REAL_PATH" crontab -l 2>/dev/null || true)
ATQ_SNAPSHOT_BEFORE=$(PATH="$SCHED_REAL_PATH" atq 2>/dev/null || true)
. "$(dirname "$ARM")/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
# shellcheck source=../lib/host-caps.sh
. "$(dirname "$ARM")/../lib/host-caps.sh"

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK 2>/dev/null || true
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export UNGUARDED_LAUNCH_OK=1
export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-shield"
mkdir -p "$ARM_RESUME_DOTENV_ROOT"
unset ARMAUTOMERGE CR_MERGE_GATE_OK HIMMEL_HEADROOM_PROXY 2>/dev/null || true
export HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_CONFIG_DIR="$TMP/himmel-config-shield"
mkdir -p "$HIMMEL_CONFIG_DIR" "$TMP/policy-home/.himmel"
export HOME="$TMP/policy-home"
export ARM_RESUME_LOG_DIR="$TMP/arm-logs"
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export ARM_RUNNER_DIR="$TMP/arm-runners"

export CLAUDE_ACCOUNT_CONFIG="$TMP/claude-account.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-arm-resume-cron-test"}}' > "$CLAUDE_ACCOUNT_CONFIG"
# shellcheck source=../lib/usage-cache-identity.sh
. "$(dirname "$ARM")/../lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}
assert_eq() { if [ "$3" = "$2" ]; then echo "PASS $1"; else echo "FAIL $1 -- expected [$2], got [$3]"; FAILED=$((FAILED + 1)); fi; }
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label — output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

FAILED=0

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"

_FT_FILE="$TMP/future-time.cache"
future_time() {
    local _now _target _value
    _now=$(date +%s)
    _target=0; _value=""
    [ -s "$_FT_FILE" ] && read -r _target _value < "$_FT_FILE"
    if [ -z "$_value" ] || [ "$(( _target - _now ))" -lt 600 ]; then
        _target=$(( _now + 1800 ))
        _value=$(python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_target")
        printf '%s %s\n' "$_target" "$_value" > "$_FT_FILE"
    fi
    printf '%s' "$_value"
}

make_handover() {
    local base="${1:-handover-$RANDOM.md}" h1="${2:-# Test handover}"
    local path="$HANDOVER_DIR/$base"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        printf 'resume_cwd: %s\n' "$WORK_REPO"
        printf -- '---\n'
        printf '%s\n' "$h1"
    } > "$path"
    printf '%s' "$path"
}

task_name_from_entry() {
    printf '%s\n' "$1" | sed 's/.*# //'
}

MACBIN="$TMP/macbin"; mkdir -p "$MACBIN"
CRON_STORE="$TMP/cron.store"; : > "$CRON_STORE"
printf '#!/bin/sh\necho "at MUST NOT be called on macOS" >&2; exit 1\n' > "$MACBIN/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN/atq"
cat > "$MACBIN/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) if [ -s "$CRON_STORE" ]; then cat "$CRON_STORE"; exit 0; else exit 1; fi ;;
  -)  cat > "$CRON_STORE" ;;
  *)  exit 0 ;;
esac
CRONEOF
cat > "$MACBIN/claude" <<CLAUDEEOF
#!/bin/sh
# version probe (arm-time claude_floor_gate): not a launch, no marker
if [ "\$1" = "--version" ]; then echo "2.1.296 (Claude Code)"; exit 0; fi
printf 'STUB-CLAUDE-INVOKED argv=%s\\n' "\$*" >> "$TMP/claude-invoked"
if [ -t 0 ]; then echo "STUB-CLAUDE stdin=tty"; else echo "STUB-CLAUDE stdin=notty"; fi
echo "STUB-CLAUDE stdin-bytes=\$(cat | wc -c | tr -d ' ')"
echo "STUB-CLAUDE-STDERR" >&2
exit 0
CLAUDEEOF
printf '#!/bin/sh\nexit 1\n' > "$MACBIN/powershell"
chmod +x "$MACBIN/at" "$MACBIN/atq" "$MACBIN/crontab" "$MACBIN/claude" "$MACBIN/powershell"
mac_env() { env PATH="$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none "$@"; }

EXPECTED_CLAUDE_Q=$(printf '%q' "$MACBIN/claude")
EXPECTED_PATH_Q=$(printf '%q' "$MACBIN:$PATH")
EXPECTED_LOGDIR_Q=$(printf '%q' "$ARM_RESUME_LOG_DIR")

HO_A=$(make_handover)
out=$(mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_A" --dry-run 2>&1)
rc=$?
assert_rc "a: macOS dry-run exits 0" 0 "$rc"
assert_contains "a: renders a crontab entry" "would add crontab entry" "$out"
entry_line=$(printf '%s\n' "$out" | sed -n 's/^    \(.*\/bin\/sh .*# HIMMEL-Resume-.*\)$/\1/p' | head -1)
assert_contains "a: crontab entry is the fixed /bin/sh <runner> shape" "/bin/sh $ARM_RUNNER_DIR/" "$entry_line"
assert_contains "a: entry keeps its trailing dedup marker" "# HIMMEL-Resume-" "$entry_line"
if [ -n "$entry_line" ] && [ "${#entry_line}" -lt 500 ]; then
    echo "PASS a: crontab entry stays short (${#entry_line} bytes), far under MAX_COMMAND"
else
    echo "FAIL a: crontab entry is ${#entry_line} bytes (expected a short fixed shape)"; FAILED=$((FAILED + 1))
fi
assert_contains "a: previewed runner section printed" "DRY arm-resume: runner (" "$out"
assert_contains "a: claude resolved ABSOLUTELY at arm time" "CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1 && $EXPECTED_CLAUDE_Q " "$out"
assert_not_contains "a: RED CONTROL — no bare claude left in the launch" "HIMMEL_ARMED_RELAUNCH=1 && claude " "$out"
assert_contains "a: arm-time PATH snapshot exported inline" "PATH=$EXPECTED_PATH_Q; export PATH" "$out"
assert_contains "a: stdin is explicit (/dev/null), not cron's undefined stdin" "< /dev/null" "$out"
assert_contains "a: output appended to a per-arm log under the log dir" ">> $EXPECTED_LOGDIR_Q/HIMMEL-Resume-" "$out"
assert_contains "a: log redirect captures stderr too" ".log 2>&1" "$out"
assert_contains "a: dry-run names the execution shape" "headless" "$out"
assert_contains "a: runner self-cleans via crontab -l" "crontab -l" "$out"
if [ -z "$(ls -A "$ARM_RUNNER_DIR" 2>/dev/null || true)" ]; then
    echo "PASS a: no runner file written under --dry-run"
else
    # shellcheck disable=SC2012  # HIMMEL-Resume-*.sh/.command names are ours (alnum); ls-over-glob is fine here
    echo "FAIL a: --dry-run wrote into $ARM_RUNNER_DIR: $(ls -A "$ARM_RUNNER_DIR" | tr '\n' ' ')"; FAILED=$((FAILED + 1))
fi
POLICY_SEED="$TMP/policy-home/.himmel/config.json"
if [ "$HOME" != "$TMP/policy-home" ]; then
    echo "FAIL a: RED CONTROL needs HOME=$TMP/policy-home, got HOME=$HOME; refusing to touch it"; FAILED=$((FAILED + 1))
else
    printf '{"policy":{"ARMAUTOMERGE":"1"}}\n' > "$POLICY_SEED"
    out_leak=$(mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_A" --dry-run 2>&1)
    assert_contains "a: RED CONTROL — a policy granting ARMAUTOMERGE in the shielded policy home reaches the armed line" "HIMMEL_ARMED_RELAUNCH=1 && ARMAUTOMERGE=1 $EXPECTED_CLAUDE_Q " "$out_leak"
    rm -f "$POLICY_SEED"
fi

HO_A2=$(make_handover)
out=$(env PATH="$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=Terminal bash "$ARM" --time "$(future_time)" --handover "$HO_A2" --dry-run 2>&1)
rc=$?
assert_rc "a-headed: macOS headed dry-run exits 0" 0 "$rc"
assert_contains "a-headed: previews a command file section" "DRY arm-resume: command file (" "$out"
assert_contains "a-headed: dry-run names the headed execution shape" "headed launch via 'open -a" "$out"
assert_contains "a-headed: headed launch still resolves claude absolutely" "CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1 && $EXPECTED_CLAUDE_Q " "$out"
assert_not_contains "a-headed: RED CONTROL — headed .command body carries no stdin/log redirect" "< /dev/null" "$out"

appdirs="$TMP/apps"; mkdir -p "$appdirs/iTerm.app" "$appdirs/Terminal.app"
HO_APP1=$(make_handover)
out=$(env PATH="$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=iTerm ARM_APP_DIRS="$appdirs" \
  bash "$ARM" --time "$(future_time)" --handover "$HO_APP1" --dry-run 2>&1)
rc=$?
assert_rc "a-appresolve: existing app dry-run exits 0" 0 "$rc"
assert_contains "a-appresolve: ARM_TERMINAL_APP wins when the app exists" "headed launch via 'open -a iTerm'" "$out"
assert_not_contains "a-appresolve: no WARN when the app exists" "WARN arm-resume: terminal app" "$out"

HO_APP2=$(make_handover)
out=$(env PATH="$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=Ghostty ARM_APP_DIRS="$appdirs" \
  bash "$ARM" --time "$(future_time)" --handover "$HO_APP2" --dry-run 2>&1)
rc=$?
assert_rc "a-appresolve: missing app dry-run still exits 0 (fail open)" 0 "$rc"
assert_contains "a-appresolve: missing app WARNs, same text as konsole-macos.sh's own" "WARN arm-resume: terminal app 'Ghostty' not found under ARM_APP_DIRS; falling back to Terminal" "$out"
assert_contains "a-appresolve: missing app falls open to Terminal.app" "headed launch via 'open -a Terminal'" "$out"

LONGDIR="$HANDOVER_DIR"
for _seg in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do
    LONGDIR="$LONGDIR/$(printf 's%.0s' $(seq 1 50))$_seg"
done
mkdir -p "$LONGDIR"
HO_LONG="$LONGDIR/long.md"
{
    printf -- '---\n'
    printf 'session_kind: test\n'
    printf 'resume_cwd: %s\n' "$WORK_REPO"
    printf -- '---\n'
    printf '# Test handover\n'
} > "$HO_LONG"
if [ "${#HO_LONG}" -gt 900 ]; then
    echo "PASS a-long: PRECONDITION the fixture handover path is >900 chars (${#HO_LONG})"
else
    echo "FAIL a-long: PRECONDITION handover path only ${#HO_LONG} chars -- not long enough to prove the fix"; FAILED=$((FAILED + 1))
fi
out=$(mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_LONG" --dry-run 2>&1)
rc=$?
assert_rc "a-long: dry-run with a ~950-char handover path still exits 0" 0 "$rc"
entry_line_long=$(printf '%s\n' "$out" | sed -n 's/^    \(.*\/bin\/sh .*# HIMMEL-Resume-.*\)$/\1/p' | head -1)
if [ -n "$entry_line_long" ] && [ "${#entry_line_long}" -lt 500 ]; then
    echo "PASS a-long: crontab entry stays short (${#entry_line_long} bytes) even with a ~950-char handover path"
else
    echo "FAIL a-long: crontab entry is ${#entry_line_long} bytes with a ~950-char handover path (would exceed MAX_COMMAND under the old inline design)"; FAILED=$((FAILED + 1))
fi
assert_contains "a-long: the long path DOES appear, just in the runner preview, not the entry" "$HO_LONG" "$out"
assert_not_contains "a-long: the long path is NOT on the crontab entry line itself" "$HO_LONG" "$entry_line_long"

PCTDIR="$TMP/arm%runners"; mkdir -p "$PCTDIR"
HO_PCT=$(make_handover)
out=$(ARM_RUNNER_DIR="$PCTDIR" mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_PCT" --dry-run 2>&1)
rc=$?
assert_rc "a-percent: dry-run with a %-bearing ARM_RUNNER_DIR still exits 0" 0 "$rc"
entry_line_pct=$(printf '%s\n' "$out" | sed -n 's/^    \(.*\/bin\/sh .*# HIMMEL-Resume-.*\)$/\1/p' | head -1)
assert_contains "a-percent: crontab entry escapes the literal % as \\%" "arm\\%runners" "$entry_line_pct"
assert_not_contains "a-percent: RED CONTROL -- entry never carries an unescaped %" "arm%runners" "$entry_line_pct"

NOCLAUDE="$TMP/noclaude"; mkdir -p "$NOCLAUDE"
cp "$MACBIN/at" "$MACBIN/atq" "$MACBIN/crontab" "$MACBIN/powershell" "$NOCLAUDE/"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v node)" > "$NOCLAUDE/node"
chmod +x "$NOCLAUDE/node"
_stripped=""
_oldifs=$IFS; IFS=:
for _d in $PATH; do
    [ -n "$_d" ] || continue
    [ -x "$_d/claude" ] && continue
    _stripped="${_stripped:+$_stripped:}$_d"
done
IFS=$_oldifs
HO_B=$(make_handover)
out=$(env PATH="$NOCLAUDE:$_stripped" OSTYPE="darwin23" ARM_TERMINAL_APP=none ARM_RUNNER_DIR="$ARM_RUNNER_DIR" bash "$ARM" --time "$(future_time)" --handover "$HO_B" --dry-run 2>&1)
rc=$?
assert_rc "b: unresolvable claude refuses rc 2 (not a silent self-removing entry)" 2 "$rc"
assert_contains "b: refusal names the cause" "'claude' not on PATH at arm time" "$out"
assert_not_contains "b: RED CONTROL — no entry rendered on refusal" "would add crontab entry" "$out"

RUNNERDIR_C="$TMP/arm-runners-c"
HO_C=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$RUNNERDIR_C" mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_C" 2>&1)
rc=$?
assert_rc "c: real macOS arm succeeds through the crontab stub" 0 "$rc"
installed=$(cat "$CRON_STORE" 2>/dev/null || true)
INSTALLED_LINE_C=$(printf '%s\n' "$installed" | grep -F '# HIMMEL-Resume-' | head -1)
TASK_NAME_C=$(task_name_from_entry "$INSTALLED_LINE_C")
RUNNER_PATH_C="$RUNNERDIR_C/$TASK_NAME_C.sh"
assert_contains "c: installed entry is the fixed /bin/sh <runner> shape" "/bin/sh $RUNNER_PATH_C # $TASK_NAME_C" "$installed"
if [ -f "$RUNNER_PATH_C" ]; then
    echo "PASS c: runner file exists on disk"
else
    echo "FAIL c: runner file missing: $RUNNER_PATH_C"; FAILED=$((FAILED + 1))
fi
_mode_c=$(host_mode_of "$RUNNER_PATH_C")
if ! host_modes_stick; then
    host_skip "c: runner file mode 700: chmod does not stick on this host (read back $_mode_c)"
elif [ "$_mode_c" = "700" ]; then
    echo "PASS c: runner file mode 700"
else
    echo "FAIL c: runner file mode=$_mode_c (expected 700)"; FAILED=$((FAILED + 1))
fi
RUNNER_BODY_C=$(cat "$RUNNER_PATH_C" 2>/dev/null)
assert_contains "c: runner bakes the absolute claude" "&& $EXPECTED_CLAUDE_Q " "$RUNNER_BODY_C"
assert_contains "c: runner exports the PATH snapshot" "PATH=$EXPECTED_PATH_Q; export PATH" "$RUNNER_BODY_C"
assert_contains "c: runner redirects stdin" "< /dev/null" "$RUNNER_BODY_C"
assert_contains "c: runner logs under the log dir" ">> $EXPECTED_LOGDIR_Q/" "$RUNNER_BODY_C"
assert_contains "c: runner carries HIMMEL_ARMED_RELAUNCH=1" "HIMMEL_ARMED_RELAUNCH=1" "$RUNNER_BODY_C"
if [ -d "$ARM_RESUME_LOG_DIR" ]; then
    echo "PASS c: log directory created at arm time"
else
    echo "FAIL c: log directory not created: $ARM_RESUME_LOG_DIR"; FAILED=$((FAILED + 1))
fi
assert_contains "c: success output names the log path" "$ARM_RESUME_LOG_DIR/" "$out"
if ls "$ARM_RESUME_LOG_DIR"/HIMMEL-Resume-*.log >/dev/null 2>&1; then
    echo "PASS c: log file probed for append at arm time (exists after the arm)"
else
    echo "FAIL c: no log file under $ARM_RESUME_LOG_DIR after a successful arm -- append was not probed"; FAILED=$((FAILED + 1))
fi
EXEC_PATH="$NOCLAUDE:/usr/bin:/bin"
_pre_claude=$(env PATH="$EXEC_PATH" /bin/sh -c 'command -v claude' 2>/dev/null || true)
if [ -z "$_pre_claude" ]; then
    echo "PASS c-exec: PRECONDITION no claude resolvable on the execution PATH"
else
    echo "FAIL c-exec: PRECONDITION a claude resolves on the execution PATH ($_pre_claude) -- refusing to execute the runner"; FAILED=$((FAILED + 1))
fi
_pre_crontab=$(env PATH="$EXEC_PATH" /bin/sh -c 'command -v crontab' 2>/dev/null || true)
if [ "$_pre_crontab" = "$NOCLAUDE/crontab" ]; then
    echo "PASS c-exec: PRECONDITION the stub crontab shadows the real one on the execution PATH"
else
    echo "FAIL c-exec: PRECONDITION crontab on the execution PATH is '$_pre_crontab', not the stub -- refusing to execute the runner"; FAILED=$((FAILED + 1))
fi
if [ ! -e "$TMP/claude-invoked" ]; then
    echo "PASS c-exec: PRECONDITION stub marker absent before execution"
else
    echo "FAIL c-exec: PRECONDITION stub marker already present before execution"; FAILED=$((FAILED + 1))
fi
if [ -z "$_pre_claude" ] && [ "$_pre_crontab" = "$NOCLAUDE/crontab" ] && [ -f "$RUNNER_PATH_C" ]; then
    exec_out=$(env PATH="$EXEC_PATH" HIMMEL_FLOW_RUNS_LEDGER="$HIMMEL_FLOW_RUNS_LEDGER" /bin/sh "$RUNNER_PATH_C" 2>&1)
    rc=$?
    assert_rc "c-exec: the runner file runs to completion under cron's PATH" 0 "$rc"
    if [ "$exec_out" = "" ]; then
        echo "PASS c-exec: nothing escaped the redirects onto cron's stdout/stderr (no cron mail)"
    else
        echo "FAIL c-exec: output escaped the redirects: $exec_out"; FAILED=$((FAILED + 1))
    fi
    if [ -s "$TMP/claude-invoked" ]; then
        echo "PASS c-exec: the runner INVOKED claude (stub marker written)"
    else
        echo "FAIL c-exec: the runner ran rc=$rc but claude was never invoked -- a passing no-op"; FAILED=$((FAILED + 1))
    fi
    assert_contains "c-exec: claude received the resume prompt" "STUB-CLAUDE-INVOKED argv=" "$(cat "$TMP/claude-invoked" 2>/dev/null)"
    exec_log=$(cat "$ARM_RESUME_LOG_DIR"/HIMMEL-Resume-*.log 2>/dev/null || true)
    assert_contains "c-exec: claude ran with NO tty" "STUB-CLAUDE stdin=notty" "$exec_log"
    assert_contains "c-exec: claude's stdin was /dev/null (0 bytes)" "STUB-CLAUDE stdin-bytes=0" "$exec_log"
    assert_contains "c-exec: claude's stderr landed in the task log (2>&1)" "STUB-CLAUDE-STDERR" "$exec_log"
    assert_not_contains "c-exec: one-shot: the entry self-removed from the crontab" "# HIMMEL-Resume-" "$(cat "$CRON_STORE" 2>/dev/null)"
    assert_contains "c-exec: the flow-ledger group ran (armed-resume row in the pinned ledger)" "armed-resume" "$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null)"
else
    echo "FAIL c-exec: preconditions not met -- runner NOT executed"; FAILED=$((FAILED + 1))
fi
: > "$CRON_STORE"
LOGDIR_C2="$TMP/arm-logs-c2"
RUNNERDIR_C2="$TMP/arm-runners-c2"
HO_C2=$(make_handover)
dry=$(ARM_RESUME_LOG_DIR="$LOGDIR_C2" ARM_RUNNER_DIR="$RUNNERDIR_C2" mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_C2" --dry-run 2>&1)
log_c2=$(printf '%s\n' "$dry" | sed -n 's/.*output appended to \(.*\))\.$/\1/p' | head -1)
assert_contains "c2: dry-run NOTE names a log file under the override dir" "$LOGDIR_C2/" "$log_c2"
mkdir -p "$log_c2"
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RESUME_LOG_DIR="$LOGDIR_C2" ARM_RUNNER_DIR="$RUNNERDIR_C2" mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_C2" 2>&1)
rc=$?
assert_rc "c2: unappendable log file refuses rc 4" 4 "$rc"
assert_contains "c2: refusal names the log file" "cannot create or append the arm log $log_c2" "$out"
installed=$(cat "$CRON_STORE" 2>/dev/null || true)
assert_not_contains "c2: RED CONTROL -- no entry installed on refusal" "# HIMMEL-Resume-" "$installed"

: > "$CRON_STORE"
echo "0 3 * * * /usr/bin/true # unrelated-job" > "$CRON_STORE"
FAILREAD="$TMP/failread"; mkdir -p "$FAILREAD"
cp "$MACBIN/at" "$MACBIN/atq" "$MACBIN/powershell" "$MACBIN/claude" "$FAILREAD/"
cat > "$FAILREAD/crontab" <<'CRONEOF'
#!/bin/sh
case "$1" in
  -l) echo "crontab: permission denied reading crontab" >&2; exit 1 ;;
  *)  exit 0 ;;
esac
CRONEOF
chmod +x "$FAILREAD/crontab"
HO_E1=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 env PATH="$FAILREAD:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none ARM_RUNNER_DIR="$TMP/arm-runners-e1" bash "$ARM" --time "$(future_time)" --handover "$HO_E1" 2>&1)
rc=$?
assert_rc "e1: arm-time crontab -l failure (not 'no crontab') refuses rc 4" 4 "$rc"
assert_contains "e1: refusal names the read failure, not an assumed-empty crontab" "refusing to treat as empty crontab" "$out"
assert_contains "e1: RED CONTROL -- unrelated job untouched on refusal" "unrelated-job" "$(cat "$CRON_STORE" 2>/dev/null)"

: > "$CRON_STORE"
echo "0 3 * * * /usr/bin/true # unrelated-job" > "$CRON_STORE"
rm -f "$TMP/claude-invoked"
TOGGLE="$TMP/toggle"; mkdir -p "$TOGGLE"
TOGGLE_RUNNER_DIR="$TMP/toggle-arm-runners"
FAIL_FLAG="$TMP/toggle-fail-l"; rm -f "$FAIL_FLAG"
cat > "$TOGGLE/crontab" <<CRONEOF
#!/bin/sh
if [ -e "$FAIL_FLAG" ] && [ "\$1" = "-l" ]; then
  echo "crontab: permission denied reading crontab" >&2
  exit 1
fi
case "\$1" in
  -l) if [ -s "$CRON_STORE" ]; then cat "$CRON_STORE"; exit 0; else exit 1; fi ;;
  -)  cat > "$CRON_STORE" ;;
  *)  exit 0 ;;
esac
CRONEOF
chmod +x "$TOGGLE/crontab"
HO_E2=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 env PATH="$TOGGLE:$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none ARM_RUNNER_DIR="$TOGGLE_RUNNER_DIR" bash "$ARM" --time "$(future_time)" --handover "$HO_E2" 2>&1)
rc=$?
assert_rc "e2: arm through the toggle stub succeeds (flag not yet set)" 0 "$rc"
installed=$(cat "$CRON_STORE" 2>/dev/null || true)
INSTALLED_LINE_E2=$(printf '%s\n' "$installed" | grep -F '# HIMMEL-Resume-' | head -1)
TASK_NAME_E2=$(task_name_from_entry "$INSTALLED_LINE_E2")
RUNNER_PATH_E2="$TOGGLE_RUNNER_DIR/$TASK_NAME_E2.sh"
if [ -f "$RUNNER_PATH_E2" ]; then
    echo "PASS e2: PRECONDITION a runner file installed to exercise self_clean"
else
    echo "FAIL e2: PRECONDITION runner file missing: $RUNNER_PATH_E2"; FAILED=$((FAILED + 1))
fi
touch "$FAIL_FLAG"
exec_out=$(env HIMMEL_FLOW_RUNS_LEDGER="$HIMMEL_FLOW_RUNS_LEDGER" /bin/sh "$RUNNER_PATH_E2" 2>&1)
if [ -s "$TMP/claude-invoked" ]; then
    echo "FAIL e2: claude was invoked despite the fire-time crontab -l failure -- self_clean fails open"; FAILED=$((FAILED + 1))
else
    echo "PASS e2: self_clean's fail-closed if/else/exit block refused to launch claude on a fire-time read failure"
fi
assert_contains "e2: RED CONTROL -- unrelated job survives a failed self-clean" "unrelated-job" "$(cat "$CRON_STORE" 2>/dev/null)"

: > "$CRON_STORE"
REAL_RM=$(command -v rm)
RUNNERDIR_F="$TMP/arm-runners-f"
XDG_F="$TMP/xdg-f"; mkdir -p "$XDG_F"
RMSTUB="$TMP/rmstub"; mkdir -p "$RMSTUB"
RM_TRIP_FLAG="$TMP/rm-trip-armed"
RUNNER_PATH_F_FLAG="$TMP/runner-path-f"
cat > "$RMSTUB/rm" <<RMEOF
#!/bin/sh
$REAL_RM "\$@"
_rc=\$?
if [ -e "$RM_TRIP_FLAG" ]; then
    _target=\$(cat "$RUNNER_PATH_F_FLAG" 2>/dev/null)
    for _a in "\$@"; do
        if [ -n "\$_target" ] && [ "\$_a" = "\$_target" ]; then
            chmod 555 "\$(dirname "\$_a")" 2>/dev/null || true
        fi
    done
fi
exit "\$_rc"
RMEOF
chmod +x "$RMSTUB/rm"

HO_F=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 XDG_RUNTIME_DIR="$XDG_F" ARM_RUNNER_DIR="$RUNNERDIR_F" mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_F" 2>&1)
rc=$?
assert_rc "f: PRECONDITION first (real) arm succeeds" 0 "$rc"
installed=$(cat "$CRON_STORE" 2>/dev/null || true)
INSTALLED_LINE_F=$(printf '%s\n' "$installed" | grep -F '# HIMMEL-Resume-' | head -1)
TASK_NAME_F=$(task_name_from_entry "$INSTALLED_LINE_F")
RUNNER_PATH_F="$RUNNERDIR_F/$TASK_NAME_F.sh"
if [ -f "$RUNNER_PATH_F" ]; then
    echo "PASS f: PRECONDITION runner file exists after the first arm"
else
    echo "FAIL f: PRECONDITION runner file missing after the first arm: $RUNNER_PATH_F"; FAILED=$((FAILED + 1))
fi
touch -d "8 days ago" "$RUNNER_PATH_F" 2>/dev/null \
    || touch -t "$(date -v -8d +%Y%m%d%H%M 2>/dev/null)" "$RUNNER_PATH_F"
printf '%s' "$RUNNER_PATH_F" > "$RUNNER_PATH_F_FLAG"
touch "$RM_TRIP_FLAG"
out2=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 env PATH="$RMSTUB:$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none XDG_RUNTIME_DIR="$XDG_F" ARM_RUNNER_DIR="$RUNNERDIR_F" bash "$ARM" --time "$(future_time)" --handover "$HO_F" --force 2>&1)
rc2=$?
chmod -R u+w "$RUNNERDIR_F" 2>/dev/null || true
rm -f "$RM_TRIP_FLAG" "$RUNNER_PATH_F_FLAG"
assert_rc "f: forced re-arm of a task whose own runner had gone stale survives a write that races the prune" 0 "$rc2"
if [ -f "$RUNNER_PATH_F" ]; then
    echo "PASS f: runner file exists after the forced re-arm (not pruned out from under its own replacement write)"
else
    echo "FAIL f: ACME-3122 -- runner file is GONE after the forced re-arm ($RUNNER_PATH_F); rc=$rc2, output: $out2"; FAILED=$((FAILED + 1))
fi
installed2=$(cat "$CRON_STORE" 2>/dev/null || true)
if grep -qF "# $TASK_NAME_F" <<<"$installed2"; then
    if [ -f "$RUNNER_PATH_F" ]; then
        echo "PASS f: the installed crontab entry's runner exists (not dangling)"
    else
        echo "FAIL f: ACME-3122 RED CONTROL -- crontab entry for $TASK_NAME_F is installed but its runner is MISSING (the exact dangling-entry bug)"; FAILED=$((FAILED + 1))
    fi
else
    echo "FAIL f: no crontab entry for $TASK_NAME_F survives the forced re-arm attempt"; FAILED=$((FAILED + 1))
fi

gnu_only=$(grep -c '{p;q}' "$ARM" || true)
if [ "${gnu_only:-0}" = "0" ]; then
    echo "PASS d: no GNU-only sed '{p;q}' left in arm-resume.sh"
else
    echo "FAIL d: arm-resume.sh still carries $gnu_only GNU-only sed '{p;q}' (BSD sed rejects it)"; FAILED=$((FAILED + 1))
fi
printf '# ABC-1 title\nbody\n' > "$TMP/h1.md"
h1=$(sed -n '/^# /{p;q;}' "$TMP/h1.md" 2>&1); rc=$?
assert_rc "d: portable '{p;q;}' form runs under this host's sed" 0 "$rc"
assert_contains "d: portable form prints the H1" "# ABC-1 title" "$h1"
: > "$CRON_STORE"
HO_D=$(make_handover "notes.md" "# ABC-1 cron portability fixture")
out=$(mac_env bash "$ARM" --time "$(future_time)" --handover "$HO_D" --dry-run 2>&1)
rc=$?
assert_rc "d: H1-keyed dry-run exits 0" 0 "$rc"
assert_contains "d: ticket inferred from the H1 via the portable sed" "HIMMEL-Resume-ABC-1" "$out"
assert_not_contains "d: no sed diagnostic on stderr" "extra characters at the end of q command" "$out"

G_HOME="$TMP/g-home"; mkdir -p "$G_HOME/.claude"
g_env() { mac_env HOME="$G_HOME" CLAUDE_CONFIG_DIR="$G_HOME/.claude" "$@"; }
SLOT_FREE_3121="$TMP/usage-free-3121.json"
printf '{"five_hour":{"utilization":0.0,"resets_at":"%s"},"seven_day":{"utilization":5.0,"resets_at":"%s"},"account":"%s"}' \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=2)).isoformat())')" \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=6)).isoformat())')" \
    "$ACCT" \
    > "$SLOT_FREE_3121"

: > "$CRON_STORE"
HO_G1=$(make_handover)
out=$(RESUME_SLOT_CACHE="$SLOT_FREE_3121" SLOT_MAX_AGE=0 g_env bash "$ARM" --handover "$HO_G1" --dry-run 2>&1)
rc=$?
assert_rc "g1: no --time (dry-run) exits 0 via the smart default" 0 "$rc"
assert_contains "g1: the omitted --time resolved through smart" "--time smart -> " "$out"
assert_contains "g1: smart reason is the bank-free ASAP slot" "bank free" "$out"
assert_not_contains "g1: RED CONTROL -- no --time/--handover required refusal" "are required" "$out"

out=$(RESUME_SLOT_CACHE="$SLOT_FREE_3121" SLOT_MAX_AGE=0 g_env bash "$ARM" --dry-run 2>&1)
rc=$?
assert_rc "g2: no --handover still refuses rc=1" 1 "$rc"
assert_contains "g2: the refusal names --handover" "--handover is required" "$out"
assert_not_contains "g2: RED CONTROL -- a missing --handover never reaches smart" "--time smart -> " "$out"

out=$(RESUME_SLOT_CACHE="$SLOT_FREE_3121" SLOT_MAX_AGE=0 g_env bash "$ARM" --time "" --handover "$HO_G1" --dry-run 2>&1)
rc=$?
assert_rc "g2b: an explicit empty --time still refuses rc=1" 1 "$rc"
assert_not_contains "g2b: RED CONTROL -- an empty --time never falls into smart" "--time smart -> " "$out"

_past_hhmm=$(python3 -c "import datetime; print((datetime.datetime.now()-datetime.timedelta(minutes=1)).strftime('%H:%M'))")
out=$(RESUME_SLOT_CACHE="$SLOT_FREE_3121" SLOT_MAX_AGE=0 g_env bash "$ARM" --time "$_past_hhmm" --handover "$HO_G1" --dry-run 2>&1)
rc=$?
assert_rc "g3: an explicit past HH:MM is refused, not defaulted (rc=9 long-gap)" 9 "$rc"
assert_contains "g3: the refusal is the long-gap guard, not a smart resolution" "Refusing without --long-gap (rc=9)" "$out"
assert_not_contains "g3: RED CONTROL -- an explicit HH:MM never reaches smart" "--time smart -> " "$out"

: > "$CRON_STORE"
HO_G4=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$TMP/arm-runners-g" \
    RESUME_SLOT_CACHE="$SLOT_FREE_3121" SLOT_MAX_AGE=0 g_env bash "$ARM" --handover "$HO_G4" 2>&1)
rc=$?
assert_rc "g4: a real arm without --time succeeds through the crontab stub" 0 "$rc"
assert_contains "g4: the omitted --time resolved through smart" "--time smart -> " "$out"
assert_contains "g4: the arm registered" "RESUME ARMED" "$out"
assert_contains "g4: crontab stub holds the armed entry" "# HIMMEL-Resume-" "$(cat "$CRON_STORE" 2>/dev/null || true)"
assert_not_contains "g4: the imperative /exit order is gone" "PLEASE /exit YOUR CURRENT CLAUDE SESSION NOW." "$out"
assert_contains "g4: the self-resume NOTE replaces it" "NOTE (self-resume only):" "$out"
assert_contains "g4: the NOTE names the different-handover case" "different handover" "$out"

: > "$CRON_STORE"
HO_G5=$(make_handover)
out=$(FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$TMP/arm-runners-g" g_env \
    bash "$ARM" --time "$(future_time)" --handover "$HO_G5" 2>&1)
rc=$?
assert_rc "g5: a real explicit-time arm succeeds through the crontab stub" 0 "$rc"
assert_contains "g5: it armed" "RESUME ARMED" "$out"
assert_not_contains "g5: the imperative /exit order is gone" "PLEASE /exit YOUR CURRENT CLAUDE SESSION NOW." "$out"
assert_contains "g5: the self-resume NOTE is present" "NOTE (self-resume only):" "$out"

CRONTAB_SNAPSHOT_AFTER=$(PATH="$SCHED_REAL_PATH" crontab -l 2>/dev/null || true)
if [ "$CRONTAB_SNAPSHOT_AFTER" != "$CRONTAB_SNAPSHOT_BEFORE" ]; then
    echo "FAIL the real crontab changed during this run -- a case leaked into the operator's live crontab:"
    diff <(printf '%s\n' "$CRONTAB_SNAPSHOT_BEFORE") <(printf '%s\n' "$CRONTAB_SNAPSHOT_AFTER") || true
    FAILED=$((FAILED + 1))
fi
ATQ_SNAPSHOT_AFTER=$(PATH="$SCHED_REAL_PATH" atq 2>/dev/null || true)
if [ "$ATQ_SNAPSHOT_AFTER" != "$ATQ_SNAPSHOT_BEFORE" ]; then
    echo "FAIL the real at queue changed during this run -- a case leaked into the operator's live at queue:"
    diff <(printf '%s\n' "$ATQ_SNAPSHOT_BEFORE") <(printf '%s\n' "$ATQ_SNAPSHOT_AFTER") || true
    FAILED=$((FAILED + 1))
fi

CS_BASH=""
for _b in /usr/bin/bash /bin/bash; do [ -x "$_b" ] && { CS_BASH="$_b"; break; }; done
CS="$TMP/cs"
mkdir -p "$CS/cg/user.slice/user-$UID.slice/user@$UID.service"
printf '%s\n' "cpuset cpu io memory pids" > "$CS/cg/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers"
printf '#!%s\nprintf "%%s\\n" "$*" >> "%s/busctl-calls"\nexit 0\n' "$CS_BASH" "$CS" > "$CS/busctl"
# shellcheck disable=SC2016  # the stub's $ expands when the stub runs
printf '#!%s\nprintf "x\\n" >> "%s/timeout-calls"\nwhile [ "${1:-}" = -k ]; do shift 3; done\nexec "$@"\n' "$CS_BASH" "$CS" > "$CS/timeout"
chmod 755 "$CS/busctl" "$CS/timeout"
CS_SD="$(cd -P "$(dirname "$ARM")" && pwd -P)"
CS_WRAP="$CS_SD/fleet-slice-exec.sh"
cs_tree() {
    local t="$1" e b
    mkdir -p "$t/scripts/handover"
    for e in "$CS_SD/../.."/* "$CS_SD/../.."/.[!.]*; do b="${e##*/}"; [ "$b" = scripts ] || [ -e "$t/$b" ] || ln -s "$e" "$t/$b"; done
    for e in "$CS_SD/.."/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$t/scripts/$b"; done
    for e in "$CS_SD"/*; do
        b="${e##*/}"
        case "$b" in arm-resume.sh|headed-arm.sh|fleet-slice-exec.sh) ;; *) ln -s "$e" "$t/scripts/handover/$b" ;; esac
    done
    cp "$CS_SD/arm-resume.sh" "$CS_SD/headed-arm.sh" "$t/scripts/handover/"
    [ "${2:-}" = nowrapper ] || [ ! -e "$CS_WRAP" ] || cp "$CS_WRAP" "$t/scripts/handover/"
    return 0
}

NOAT="$TMP/noat"; mkdir -p "$NOAT"
for _f in /usr/bin/* /bin/*; do
    case "${_f##*/}" in at|atq|atrm|batch|crontab|claude) ;; *) ln -sf "$_f" "$NOAT/${_f##*/}" 2>/dev/null ;; esac
done
LINBIN="$TMP/linbin"; mkdir -p "$LINBIN"
CS_REC="$TMP/cs-claude-rec"
cp "$MACBIN/crontab" "$MACBIN/powershell" "$LINBIN/"
cat > "$LINBIN/claude" <<CLAUDEEOF
#!/bin/sh
if [ "\$1" = "--version" ]; then echo "2.1.296 (Claude Code)"; exit 0; fi
printf 'run armauto=%s argc=%s\n' "\${ARMAUTOMERGE-unset}" "\$#" >> "$CS_REC"
exit \${CS_CLAUDE_RC:-0}
CLAUDEEOF
chmod +x "$LINBIN/claude"
ln -sf "$(command -v python3)" "$NOAT/python3"
ln -sf "$(command -v node)" "$NOAT/node"
ln -sf "$(command -v jq)" "$NOAT/jq"
CS_PATH="$LINBIN:$NOAT"
cs_lin() { env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
    PATH="$CS_PATH" OSTYPE=linux-gnu ARM_TERMINAL_APP=none "$@"; }
CS_CLAUDE_Q=$(printf '%q' "$LINBIN/claude")
cs_runs() { if [ -f "$CS_REC" ]; then awk '/^run /{n++} END{print n+0}' "$CS_REC"; else echo 0; fi; }
CS_FLEET_DEF="_himmel_fleet() { if [ -r $CS_WRAP ]; then $CS_BASH -p $CS_WRAP $CS/busctl $CS/timeout $ARM_RESUME_LOG_DIR/HIMMEL-Resume-"

: > "$CRON_STORE"
HO_CS=$(make_handover)
out=$(cs_lin bash "$ARM" --time "$(future_time)" --handover "$HO_CS" --dry-run --no-automerge 2>&1)
rc=$?
assert_rc "CS1 a Linux crontab dry-run exits 0" 0 "$rc"
assert_contains "CS1 the tail opens with the _himmel_fleet definition" "$CS_FLEET_DEF" "$out"
assert_contains "CS1 the else branch runs the command as it was" "else \"\$@\"; fi; }" "$out"
assert_contains "CS1 the claude call goes through _himmel_fleet" "_himmel_fleet $CS_CLAUDE_Q " "$out"
assert_not_contains "CS1 no bare claude call is left" "HIMMEL_ARMED_RELAUNCH=1 && $CS_CLAUDE_Q " "$out"

cs_fire() {
    local tag="$1" crc="$2"; shift 2
    local rdir="$TMP/cs-runners-$tag" ho
    : > "$CRON_STORE"; rm -f "$CS_REC" "$CS/busctl-calls"
    ho=$(make_handover)
    FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$rdir" cs_lin bash "$ARM" --time "$(future_time)" --handover "$ho" "$@" >"$TMP/cs-arm-$tag.out" 2>&1
    CS_ARM_RC=$?
    CS_TASK=$(task_name_from_entry "$(grep -F '# HIMMEL-Resume-' "$CRON_STORE" | head -1)")
    CS_RUNNER="$rdir/$CS_TASK.sh"
    env PATH="$CS_PATH" CS_CLAUDE_RC="$crc" HIMMEL_FLOW_RUNS_LEDGER="$HIMMEL_FLOW_RUNS_LEDGER" /bin/sh "$CS_RUNNER" >"$TMP/cs-run-$tag.out" 2>&1
    CS_RUN_RC=$?
}
cs_fire plain 3 --no-automerge
assert_rc "CS2 the Linux arm through the stub crontab succeeds" 0 "$CS_ARM_RC"
assert_contains "CS2 the runner carries the _himmel_fleet definition" "_himmel_fleet() {" "$(cat "$CS_RUNNER" 2>/dev/null)"
assert_eq "CS2 the stub claude ran once through the fire-check block" "1" "$(cs_runs)"
assert_rc "CS2 the tail sees claude's rc through the wrapper" 3 "$CS_RUN_RC"
assert_contains "CS2 the stub busctl was called by the wrapper" "StartTransientUnit" "$(cat "$CS/busctl-calls" 2>/dev/null)"
cs_fire auto 0 --automerge
assert_contains "CS2 the env prefix (ARMAUTOMERGE=1) reaches the stub claude through the wrapper" "armauto=1" "$(cat "$CS_REC" 2>/dev/null)"
assert_eq "CS2 an automerge arm ran claude once" "1" "$(cs_runs)"

MANPY="$TMP/cs-manpy"; mkdir -p "$MANPY"
REAL_PY3=$(command -v python3)
cat > "$MANPY/python3" <<PYEOF
#!/bin/sh
case " \$* " in
    *fleet_runtime.py*" resolve "*) printf '{"managed":true,"manifest":"","slots":"$TMP/cs-slots"}\n'; exit 0 ;;
    *fleet_runtime.py*" run "*) while [ "\$#" -gt 0 ] && [ "\$1" != -- ]; do shift; done; shift; exec "\$@" ;;
esac
exec "$REAL_PY3" "\$@"
PYEOF
chmod +x "$MANPY/python3"
CS_PATH_SAVE="$CS_PATH"; CS_PATH="$MANPY:$CS_PATH"
cs_fire managed 0 --automerge
CS_PATH="$CS_PATH_SAVE"
assert_contains "CS2 managed: the runner hands the launch to the runtime's bash -c" "fleet_runtime.py run" "$(cat "$CS_RUNNER" 2>/dev/null)"
assert_contains "CS2 managed: the definition travels inside the bash -c body (quoted, so no bare parentheses)" "_himmel_fleet" "$(cat "$CS_RUNNER" 2>/dev/null)"
assert_eq "CS2 managed: the stub claude ran once" "1" "$(cs_runs)"
assert_contains "CS2 managed: the env prefix reaches the stub claude" "armauto=1" "$(cat "$CS_REC" 2>/dev/null)"

cs_tree "$TMP/cs-tree"
cs_tree_fire() {
    local tag="$1" tree="$2" rdir ho
    rdir="$TMP/cs-runners-$tag"
    : > "$CRON_STORE"; rm -f "$CS_REC"
    ho=$(make_handover)
    FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$rdir" cs_lin bash "$tree/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$ho" >/dev/null 2>&1
    CS_TASK=$(task_name_from_entry "$(grep -F '# HIMMEL-Resume-' "$CRON_STORE" | head -1)")
    rm -f "$tree/scripts/handover/fleet-slice-exec.sh"
    env PATH="$CS_PATH" HIMMEL_FLOW_RUNS_LEDGER="$HIMMEL_FLOW_RUNS_LEDGER" /bin/sh "$rdir/$CS_TASK.sh" >/dev/null 2>&1
}
cs_tree_fire del "$TMP/cs-tree"
assert_eq "CS3 the wrapper deleted after the arm: the stub claude still runs once" "1" "$(cs_runs)"
cs_tree "$TMP/cs-mut"
# shellcheck disable=SC2016  # the pattern is literal text
sed 's/if \[ -r \$q_cs_wrap \]; then/if true; then/g' "$TMP/cs-mut/scripts/handover/arm-resume.sh" > "$TMP/cs-mut/mut.new" && mv "$TMP/cs-mut/mut.new" "$TMP/cs-mut/scripts/handover/arm-resume.sh"
if cmp -s "$ARM" "$TMP/cs-mut/scripts/handover/arm-resume.sh"; then echo "FAIL CS3 mutation (ii) changed nothing"; FAILED=$((FAILED + 1)); fi
cs_tree_fire mut "$TMP/cs-mut"
assert_eq "CS3 mutation (ii): without the [ -r ] guard the deleted-wrapper row goes RED (claude never runs)" "0" "$(cs_runs)"

TCC="$TMP/tcc"; mkdir -p "$TCC"
TCC_FLAG="$TMP/tcc-deny-write"; rm -f "$TCC_FLAG"
cat > "$TCC/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) if [ -s "$CRON_STORE" ]; then cat "$CRON_STORE"; exit 0; else exit 1; fi ;;
  -)  if [ -e "$TCC_FLAG" ]; then cat >/dev/null; echo "crontab: Operation not permitted" >&2; exit 1; fi; cat > "$CRON_STORE" ;;
  *)  exit 0 ;;
esac
CRONEOF
chmod +x "$TCC/crontab"
: > "$CRON_STORE"; rm -f "$TMP/claude-invoked"
TCC_RUNNERS="$TMP/tcc-arm-runners"
HO_T=$(make_handover)
tcc_arm() {
    FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 env PATH="$TCC:$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none ARM_RUNNER_DIR="$TCC_RUNNERS" bash "$ARM" --time "$(future_time)" --handover "$HO_T" >/dev/null 2>&1
}
tcc_fire() { env PATH="$TCC:$PATH" HIMMEL_FLOW_RUNS_LEDGER="$HIMMEL_FLOW_RUNS_LEDGER" /bin/sh "$TCC_RUNNERS/$TCC_TASK.sh" 2>&1; }
tcc_runs() { if [ -f "$TMP/claude-invoked" ]; then grep -c STUB-CLAUDE-INVOKED "$TMP/claude-invoked"; else echo 0; fi; }
tcc_arm
assert_rc "t: PRECONDITION the arm succeeds" 0 "$?"
TCC_TASK=$(task_name_from_entry "$(grep -F '# HIMMEL-Resume-' "$CRON_STORE" | head -1)")
touch "$TCC_FLAG"
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP t: running as root, a read-only dir does not stop the marker"
else
    chmod 555 "$TCC_RUNNERS"
    tcc_fire >/dev/null
    chmod 700 "$TCC_RUNNERS"
    assert_eq "t: no launch when the entry can be neither removed nor marked" "0" "$(tcc_runs)"
fi
tcc_out=$(tcc_fire)
assert_eq "t: the first fire launches even when the entry cannot be removed" "1" "$(tcc_runs)"
assert_contains "t: the failed removal is reported" "could not remove" "$tcc_out"
assert_contains "t: the failed removal is recorded in the arm log" "could not remove" "$(cat "$ARM_RESUME_LOG_DIR/$TCC_TASK.log" 2>/dev/null)"
tcc_out=$(tcc_fire)
assert_rc "t: the refused re-launch exits 0" 0 "$?"
assert_eq "t: the next day's fire does not launch again" "1" "$(tcc_runs)"
assert_contains "t: the refused re-launch says why" "already fired" "$tcc_out"
rm -f "$TCC_FLAG"
: > "$CRON_STORE"
tcc_arm
assert_rc "t: PRECONDITION the same handover re-arms" 0 "$?"
tcc_fire >/dev/null
assert_eq "t: a re-arm launches again" "2" "$(tcc_runs)"

DAYBIN="$TMP/daybin"; mkdir -p "$DAYBIN"
FAKE_NOW="$TMP/fake-now"
cat > "$DAYBIN/date" <<DATEEOF
#!/bin/sh
if [ "\$*" = "+%s" ] && [ -s "$FAKE_NOW" ]; then cat "$FAKE_NOW"; else exec "$(command -v date)" "\$@"; fi
DATEEOF
chmod +x "$DAYBIN/date"
SLOT_AHEAD="$TMP/usage-3d.json"
RESET_3D=$(( ($(date +%s) + 259200) / 60 * 60 ))
python3 - "$SLOT_AHEAD" "$RESET_3D" "$ACCT" <<'PY'
import datetime as d, json, sys
iso = lambda t: d.datetime.fromtimestamp(t, d.timezone.utc).isoformat()
reset = int(sys.argv[2])
json.dump({"five_hour": {"utilization": 0.0, "resets_at": iso(reset - 259200 + 7200)},
           "seven_day": {"utilization": 100.0, "resets_at": iso(reset)}, "account": sys.argv[3]}, open(sys.argv[1], "w"))
PY
day_arm() {
    local rdir="$TMP/arm-runners-$1" ho line; shift
    : > "$CRON_STORE"; rm -f "$TMP/claude-invoked" "$FAKE_NOW"
    ho=$(make_handover)
    FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 ARM_RUNNER_DIR="$rdir" RESUME_SLOT_CACHE="$SLOT_AHEAD" SLOT_MAX_AGE=0 \
        env TZ=UTC0 PATH="$DAYBIN:$MACBIN:$PATH" OSTYPE="darwin23" ARM_TERMINAL_APP=none bash "$ARM" --handover "$ho" "$@" >"$TMP/day-arm.out" 2>&1
    line=$(grep -F '# HIMMEL-Resume-' "$CRON_STORE" | head -1)
    DAY_RUNNER="$rdir/$(task_name_from_entry "$line").sh"
    DAY_AT=$(printf '%s\n' "$line" | awk '{ print ($2 * 60 + $1) * 60 }')
}
day_fire() { printf '%s\n' "$1" > "$FAKE_NOW"; /bin/sh "$DAY_RUNNER" >/dev/null 2>&1; assert_rc "u: the runner exits 0 ($2)" 0 "$?"; }
day_entries() { grep -cF '# HIMMEL-Resume-' "$CRON_STORE" || true; }

day_arm ahead --time smart --long-gap --force
assert_eq "u: PRECONDITION a start planned three days ahead is installed" "1" "$(day_entries)"
assert_eq "u: PRECONDITION the entry holds the planned minute" "$(( RESET_3D % 86400 ))" "$DAY_AT"
day_early() {
    day_fire "$1" "$2"
    assert_eq "u: no launch $2" "0" "$(tcc_runs)"
    assert_eq "u: the entry stays $2" "1" "$(day_entries)"
}
day_early "$((RESET_3D - 172800))" "two days early"
day_early "$((RESET_3D - 86400))" "one day early"
day_early "$((RESET_3D - 82800))" "one day early across a spring change"
day_fire "$RESET_3D" "the planned minute"
assert_eq "u: it launches on the planned day" "1" "$(tcc_runs)"
assert_eq "u: and the entry removes itself" "0" "$(day_entries)"
day_arm spring --time smart --long-gap --force
day_fire "$((RESET_3D - 3600))" "an hour early"
assert_eq "u: a tick an hour before the planned moment launches, as across a spring change" "1" "$(tcc_runs)"
SOON_AT=$(( ($(date +%s) + 1800) / 60 * 60 ))
day_arm soon --time "$(printf '%02d:%02d' "$(( SOON_AT % 86400 / 3600 ))" "$(( SOON_AT % 3600 / 60 ))")"
assert_eq "u: PRECONDITION the entry holds the minute asked for" "$(( SOON_AT % 86400 ))" "$DAY_AT"
day_fire "$SOON_AT" "a start within the day"
assert_eq "u: a start planned within the next day launches at its time" "1" "$(tcc_runs)"
rm -f "$FAKE_NOW"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
