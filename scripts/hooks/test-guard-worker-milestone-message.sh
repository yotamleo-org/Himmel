#!/usr/bin/env bash
# Suite for scripts/hooks/guard-worker-milestone-message.sh: a chief-spawned
# worker (HIMMEL_CONSOLE_LEG=1) that sends READY, MERGED, WRAPPED, LIVE,
# RESOLVED or CHECKPOINT as a message (SendMessage, or the himmel-bus send tool)
# is denied, and the deny names scripts/handover/chief-kit/append-results.sh.
#
# Every case runs the hook under `env -u` for all four markers first, so a
# worker running this suite cannot skew a row. Every allow row except the chief
# legs of M4 sets HIMMEL_CONSOLE_LEG=1 and sits in a block with a deny control
# (the M1 payload under the plain worker environment), so an allow is never just
# an early exit.
#
# SETTINGS_FILE (default: the repo's .claude/settings.json) is the file M9 reads,
# so a mutation check can point it at a scratch copy.
#
# bash 3.2-safe. Platform guard: plain env vars + jq, no git/path work.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
HOOK="$HOOKS/guard-worker-milestone-message.sh"
SETTINGS_FILE="${SETTINGS_FILE:-$REPO/.claude/settings.json}"
APPEND="scripts/handover/chief-kit/append-results.sh"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

if [ ! -r "$HOOK" ]; then
    bad "hook file missing or unreadable: $HOOK"
    printf '\n%d passed, %d failed\n' "$pass" "$fail"
    exit 1
fi
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

BASH_BIN="$(command -v bash)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/milestone-msg.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

run() {
    local json="$1"; shift
    OUT="$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_RELEASE_MANAGER -u HIMMEL_CONSOLE_JUDGE -u MILESTONE_MESSAGE_OK \
        "$@" "$BASH_BIN" "$HOOK" <<< "$json" 2>"$TMP/err")"
    RC=$?
    ERR="$(cat "$TMP/err")"
}

sm()  { jq -cn --arg m "$1" '{tool_name:"SendMessage",tool_input:{to:"chief",message:$m}}'; }
bus() { jq -cn --arg t "$1" --arg b "$2" '{tool_name:$t,tool_input:{to:"chief",b:$b}}'; }

BUS=mcp__himmel-bus__send
BUSP=mcp__plugin_himmel-bus_himmel-bus__send
M1="$(sm 'READY 5929 0123456789abcdef0123456789abcdef01234567 GREEN')"

deny() {
    local label="$1" json="$2"; shift 2
    run "$json" "$@"
    if [ "$RC" -eq 2 ] \
        && [ "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = "deny" ] \
        && [ -n "$ERR" ]; then ok "$label"; else
        bad "$label - expected deny, got rc=$RC out=$OUT err=$ERR"; fi
}

allow() {
    local label="$1" json="$2"; shift 2
    run "$json" "$@"
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ]; then ok "$label"; else
        bad "$label - expected silent allow, got rc=$RC out=$OUT err=$ERR"; fi
}

ctl() { deny "control: worker READY is denied" "$M1" HIMMEL_CONSOLE_LEG=1; }

echo "== M1: a worker's READY by SendMessage is denied =="
deny "M1 READY -> deny" "$M1" HIMMEL_CONSOLE_LEG=1
run "$M1" HIMMEL_CONSOLE_LEG=1
case "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)" in
    *"$APPEND"*) ok "M1 reason names append-results.sh" ;;
    *) bad "M1 reason missing $APPEND - got: $OUT" ;;
esac

echo "== M2: the other five markers are denied =="
for t in 'MERGED 5929 abc' 'WRAPPED the leg is done' 'LIVE — started' 'RESOLVED — ruling received' 'CHECKPOINT abc pushed'; do
    deny "M2 ${t%% *} -> deny" "$(sm "$t")" HIMMEL_CONSOLE_LEG=1
done

echo "== M3: the six pass markers go through =="
ctl
for t in 'FINDING x' 'BLOCKED x' 'MAIN-RED ci x' 'ORPHAN PR 1 x' 'CONSULT a :: b :: c' 'JUDGE-REQUEST 1 abc'; do
    allow "M3 ${t%% *} -> allow" "$(sm "$t")" HIMMEL_CONSOLE_LEG=1
done

echo "== M4: the exemptions =="
ctl
allow "M4 chief (marker unset): READY -> allow" "$M1"
allow "M4 chief (marker 0): READY -> allow" "$M1" HIMMEL_CONSOLE_LEG=0
allow "M4 release manager: READY TAG-READY -> allow" \
    "$(sm 'READY v1.1.3 abc TAG-READY /p/doc.md')" HIMMEL_CONSOLE_LEG=1 HIMMEL_RELEASE_MANAGER=1
allow "M4 release manager: WRAPPED -> allow" "$(sm 'WRAPPED x')" HIMMEL_CONSOLE_LEG=1 HIMMEL_RELEASE_MANAGER=1
allow "M4 judge: LIVE -> allow" "$(sm 'LIVE — x')" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1
allow "M4 judge: WRAPPED -> allow" "$(sm 'WRAPPED x')" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1
for t in 'READY 1 abc GREEN' 'MERGED 1 abc' 'RESOLVED x' 'CHECKPOINT abc'; do
    deny "M4 judge: ${t%% *} -> deny" "$(sm "$t")" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1
done

echo "== M5: the himmel-bus tool =="
ctl
deny "M5 $BUS READY -> deny" "$(bus "$BUS" 'READY 1 abc GREEN')" HIMMEL_CONSOLE_LEG=1
deny "M5 $BUSP READY -> deny" "$(bus "$BUSP" 'READY 1 abc GREEN')" HIMMEL_CONSOLE_LEG=1
allow "M5 $BUS FINDING -> allow" "$(bus "$BUS" 'FINDING x')" HIMMEL_CONSOLE_LEG=1
allow "M5 READY in s only -> allow" \
    "$(jq -cn --arg t "$BUS" '{tool_name:$t,tool_input:{to:"chief",b:"plain body",s:"READY 1 abc"}}')" HIMMEL_CONSOLE_LEG=1

echo "== M6: the off switch =="
ctl
allow "M6 MILESTONE_MESSAGE_OK=1 READY -> allow" "$M1" HIMMEL_CONSOLE_LEG=1 MILESTONE_MESSAGE_OK=1

echo "== M7: fails open =="
ctl
allow "M7 malformed stdin -> allow" '{not json' HIMMEL_CONSOLE_LEG=1
allow "M7 empty stdin -> allow" '' HIMMEL_CONSOLE_LEG=1
allow "M7 SendMessage with no message -> allow" '{"tool_name":"SendMessage","tool_input":{"to":"chief"}}' HIMMEL_CONSOLE_LEG=1
allow "M7 message as object -> allow" '{"tool_name":"SendMessage","tool_input":{"message":{"a":"READY x"}}}' HIMMEL_CONSOLE_LEG=1
allow "M7 message as number -> allow" '{"tool_name":"SendMessage","tool_input":{"message":5}}' HIMMEL_CONSOLE_LEG=1
allow "M7 bus b as number -> allow" "$(jq -cn --arg t "$BUS" '{tool_name:$t,tool_input:{b:7}}')" HIMMEL_CONSOLE_LEG=1
allow "M7 other tool named READY -> allow" '{"tool_name":"Write","tool_input":{"message":"READY x"}}' HIMMEL_CONSOLE_LEG=1
NOJQ="$TMP/nojq"; mkdir -p "$NOJQ"
ln -s "$BASH_BIN" "$NOJQ/bash"; ln -s "$(command -v cat)" "$NOJQ/cat"
allow "M7b no jq on PATH -> allow" "$M1" HIMMEL_CONSOLE_LEG=1 PATH="$NOJQ"
ctl

echo "== M8: the marker table =="
ctl
deny "M8 leading spaces -> deny" "$(sm '   READY x')" HIMMEL_CONSOLE_LEG=1
deny "M8 MERGED. -> deny" "$(sm 'MERGED.')" HIMMEL_CONSOLE_LEG=1
deny "M8 WRAPPED: -> deny" "$(sm 'WRAPPED: done')" HIMMEL_CONSOLE_LEG=1
deny "M8 bare READY -> deny" "$(sm 'READY')" HIMMEL_CONSOLE_LEG=1
allow "M8 READY-TO-SIGN -> allow" "$(sm 'READY-TO-SIGN spec=x')" HIMMEL_CONSOLE_LEG=1
allow "M8 ready (lowercase) -> allow" "$(sm 'ready to merge?')" HIMMEL_CONSOLE_LEG=1
allow "M8 pasted bullet -> allow" "$(sm '- 21:30 READY 1 abc GREEN')" HIMMEL_CONSOLE_LEG=1
allow "M8 READY on a later line -> allow" "$(sm "$(printf 'FINDING details\nREADY copied from the log')")" HIMMEL_CONSOLE_LEG=1
allow "M8 READYX -> allow" "$(sm 'READYX')" HIMMEL_CONSOLE_LEG=1
allow "M8 READY_2 -> allow" "$(sm 'READY_2 x')" HIMMEL_CONSOLE_LEG=1

echo "== M9: the wiring =="
if jq -e '[.hooks.PreToolUse[] | select(any(.hooks[]?; (.command // "") | contains("guard-worker-milestone-message.sh")))
         | .matcher | split("|")] | any(index("SendMessage") != null and index("mcp__himmel-bus__send") != null and index("mcp__plugin_himmel-bus_himmel-bus__send") != null)' \
    "$SETTINGS_FILE" >/dev/null 2>&1; then ok "M9 a matcher names SendMessage and $BUS"; else
    bad "M9 no PreToolUse entry running the hook names SendMessage and $BUS"; fi
if jq -e '[.hooks.PreToolUse[] | select(any(.hooks[]?; (.command // "") | contains("guard-worker-milestone-message.sh")))
         | .matcher | split("|")] | length > 0 and all(index("Bash") == null)' \
    "$SETTINGS_FILE" >/dev/null 2>&1; then ok "M9 no Bash matcher runs the hook"; else
    bad "M9 a Bash matcher runs the hook, or the hook is not wired"; fi

echo "== M10: the deny text =="
run "$M1" HIMMEL_CONSOLE_LEG=1
reason="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$reason" in
    *"$APPEND"*) ok "M10 reason names $APPEND" ;;
    *) bad "M10 reason missing $APPEND - got: $reason" ;;
esac
case "$reason$ERR" in
    *MILESTONE_MESSAGE_OK*) bad "M10 deny text names the off switch" ;;
    *) ok "M10 deny text does not name the off switch" ;;
esac
case "$ERR" in
    *"$APPEND"*) ok "M10 stderr carries the same text" ;;
    *) bad "M10 stderr missing $APPEND - got: $ERR" ;;
esac

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
