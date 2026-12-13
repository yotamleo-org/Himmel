#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-worker-wakeup.sh: a
# chief-spawned worker (HIMMEL_CONSOLE_LEG=1, set by headed-arm-worker.sh) calling
# ScheduleWakeup is denied — each self-scheduled wake re-reads the worker's whole
# context to find "not yet". Covers: marker+tool -> deny with a `worker wakeup-deny:`
# reason, marker unset / not "1" -> allow with ZERO output (context cost 0 for a
# non-worker), marker+other tool -> allow with zero output, malformed/empty stdin ->
# allow (fail-open; a hook crash must never lock an operator out). The old
# path guard-worker-wakeup.sh forwards here and denies the same; HIMMEL_WORKER=1
# alone is not the worker marker.
#
# HIMMEL_CONSOLE_LEG is set/unset explicitly per case (this suite itself is
# usually run from inside a worker, which already exports it): every case runs under
# `env -u HIMMEL_CONSOLE_LEG` first, so an inherited marker never leaks in.
#
# bash 3.2-safe. Platform guard: plain env var + jq checks, no git/path work.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-worker-wakeup.sh"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

WAKE='{"tool_name":"ScheduleWakeup","tool_input":{"delaySeconds":270,"prompt":"x","reason":"poll"}}'
WG_TMP="$(mktemp -d -t worker-wakeup.XXXXXX)" || exit 1
trap 'rm -rf "$WG_TMP"' EXIT
WG_ON_CFG="$WG_TMP/wg-on"
mkdir -p "$WG_ON_CFG"
printf '{"policy":{"workflowGuards":{"worker_wakeup":true}}}\n' > "$WG_ON_CFG/config.json"

check() {
    local label="$1" expect="$2" json="$3"; shift 3
    local rc got
    HIMMEL_CONFIG_DIR="$WG_ON_CFG" env -u HIMMEL_CONSOLE_LEG "$@" bash "$HOOK" <<< "$json" >/dev/null 2>&1
    rc=$?
    case "$rc" in
        0) got=allow ;;
        2) got=block ;;
        *) got="?(rc=$rc)" ;;
    esac
    if [ "$got" = "$expect" ]; then ok "$label"; else
        bad "$label - expected $expect got $got"; fi
}

silent() {
    local label="$1" json="$2"; shift 2
    local out
    out="$(HIMMEL_CONFIG_DIR="$WG_ON_CFG" env -u HIMMEL_CONSOLE_LEG "$@" bash "$HOOK" <<< "$json" 2>&1)"
    if [ -z "$out" ]; then ok "$label"; else
        bad "$label - expected no output, got: $out"; fi
}

echo "== default OFF =="
if HIMMEL_CONFIG_DIR="$WG_TMP/none" env -u HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_LEG=1 bash "$HOOK" <<< "$WAKE" >/dev/null 2>&1; then
    ok "default OFF allows ScheduleWakeup in chief worker"
else
    bad "default OFF unexpectedly blocked ScheduleWakeup"
fi

echo "== marker set + ScheduleWakeup -> deny (when worker_wakeup=true) =="
check "marker + ScheduleWakeup -> deny" block "$WAKE" HIMMEL_CONSOLE_LEG=1
out="$(HIMMEL_CONFIG_DIR="$WG_ON_CFG" env -u HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_LEG=1 bash "$HOOK" <<< "$WAKE" 2>/dev/null)"
reason="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$reason" in
    "worker wakeup-deny: "*) ok "stdout JSON reason starts with 'worker wakeup-deny: '" ;;
    *) bad "stdout JSON reason not 'worker wakeup-deny: ...' - got: $out" ;;
esac
case "$reason" in
    *"check-ci.sh <pr> --max-wait"*) ok "reason names the foreground replacement" ;;
    *) bad "reason missing check-ci.sh <pr> --max-wait - got: $reason" ;;
esac
decision="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
if [ "$decision" = "deny" ]; then ok "permissionDecision is deny"; else
    bad "permissionDecision not deny - got: $decision"; fi
err="$(HIMMEL_CONFIG_DIR="$WG_ON_CFG" env -u HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_LEG=1 bash "$HOOK" <<< "$WAKE" 2>&1 >/dev/null)"
case "$err" in
    "worker wakeup-deny: "*) ok "stderr carries the same deny text" ;;
    *) bad "stderr not 'worker wakeup-deny: ...' - got: $err" ;;
esac

echo "== marker unset / not 1 -> allow, zero output (context cost 0) =="
check "no marker + ScheduleWakeup -> allow" allow "$WAKE"
printf -v padding '%1048576s' ''
check "no marker + large stdin -> allow without SIGPIPE" allow "$WAKE$padding"
silent "no marker + ScheduleWakeup -> no output" "$WAKE"
check "marker=0 + ScheduleWakeup -> allow" allow "$WAKE" HIMMEL_CONSOLE_LEG=0
silent "marker=0 + ScheduleWakeup -> no output" "$WAKE" HIMMEL_CONSOLE_LEG=0
check "marker empty + ScheduleWakeup -> allow" allow "$WAKE" HIMMEL_CONSOLE_LEG=

echo "== marker set + a different tool_name -> allow, zero output =="
check "marker + Write -> allow" allow \
    '{"tool_name":"Write","tool_input":{"file_path":"x.txt"}}' HIMMEL_CONSOLE_LEG=1
silent "marker + Write -> no output" \
    '{"tool_name":"Write","tool_input":{"file_path":"x.txt"}}' HIMMEL_CONSOLE_LEG=1
check "marker + Bash -> allow" allow \
    '{"tool_name":"Bash","tool_input":{"command":"sleep 1"}}' HIMMEL_CONSOLE_LEG=1

echo "== malformed/empty stdin -> allow (fail-open) =="
check "marker + malformed JSON -> allow" allow '{not json' HIMMEL_CONSOLE_LEG=1
check "marker + empty stdin -> allow" allow '' HIMMEL_CONSOLE_LEG=1
silent "marker + malformed JSON -> no output" '{not json' HIMMEL_CONSOLE_LEG=1

echo "== HIMMEL_WORKER=1 is not the worker marker =="
check "HIMMEL_WORKER=1 alone + ScheduleWakeup -> allow" allow "$WAKE" HIMMEL_WORKER=1
silent "HIMMEL_WORKER=1 alone + ScheduleWakeup -> no output" "$WAKE" HIMMEL_WORKER=1

echo "== the old path forwards to this hook =="
HOOK="$HOOKS/guard-worker-wakeup.sh"
check "old path: marker + ScheduleWakeup -> deny" block "$WAKE" HIMMEL_CONSOLE_LEG=1
silent "old path: no marker + ScheduleWakeup -> no output" "$WAKE"

echo "== a missing workflow-guards.sh enforces =="
NOLIB="$WG_TMP/nolib/scripts/hooks"
mkdir -p "$NOLIB"
cp "$HOOK" "$NOLIB/"
cp -R "$(dirname "$HOOK")/lib" "$NOLIB/"
NOLIB_HOOK="$NOLIB/$(basename "$HOOK")"
HOOK="$NOLIB_HOOK"
check "missing workflow-guards.sh -> deny" block "$WAKE" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONFIG_DIR="$WG_TMP/none"
check "missing workflow-guards.sh, no marker -> allow" allow "$WAKE" HIMMEL_CONFIG_DIR="$WG_TMP/none"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
