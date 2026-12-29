#!/usr/bin/env bash
# Tests for scripts/hooks/block-subagent-park.sh.
#
# Usage: bash scripts/hooks/test-block-subagent-park.sh
#
# Every case below feeds a real payload to the REAL hook script and asserts
# on ITS exit status / output — none of this replicates the hook's own logic
# (a control that just re-implements the gate proves nothing: delete the gate
# and it still passes).
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-subagent-park.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

BASH_ABS=$(command -v bash)
if [ -z "$BASH_ABS" ]; then
    echo "FATAL: cannot resolve bash on PATH" >&2
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-subagent-park.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "ok   $label (rc=$actual)"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        fail=$((fail + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — missing '$needle'"
        echo "  actual: $haystack"
        fail=$((fail + 1))
    fi
}

WG_ON_CFG="$TMP/wg-on"
mkdir -p "$WG_ON_CFG"
printf '{"policy":{"workflowGuards":{"subagent_park":true}}}\n' > "$WG_ON_CFG/config.json"

run_hook() {
    local name="$1" json="$2"; shift 2
    printf '%s' "$json" | env HIMMEL_CONFIG_DIR="$WG_ON_CFG" "$@" "$BASH_ABS" "$HOOK" \
        >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

combined_output() { cat "$TMP/out-$1" "$TMP/err-$1" 2>/dev/null; }

SUBAGENT_BG='{"agent_id":"sub-1","tool_name":"Bash","tool_input":{"command":"sleep 300","run_in_background":true}}'
SUBAGENT_MONITOR='{"agent_id":"sub-1","tool_name":"Monitor","tool_input":{}}'
MAIN_BG='{"tool_name":"Bash","tool_input":{"command":"sleep 300","run_in_background":true}}'
SUBAGENT_FG='{"agent_id":"sub-1","tool_name":"Bash","tool_input":{"command":"echo hi"}}'

echo "=== Default OFF (no config): subagent parking allowed by default ==="

RC_DEF_BG=$(printf '%s' "$SUBAGENT_BG" | env HIMMEL_CONFIG_DIR="$TMP/none" "$BASH_ABS" "$HOOK" >"$TMP/out-def-bg" 2>"$TMP/err-def-bg"; echo $?)
assert_rc "0a. default OFF allows subagent Bash run_in_background:true" 0 "$RC_DEF_BG"

RC_DEF_MON=$(printf '%s' "$SUBAGENT_MONITOR" | env HIMMEL_CONFIG_DIR="$TMP/none" "$BASH_ABS" "$HOOK" >"$TMP/out-def-mon" 2>"$TMP/err-def-mon"; echo $?)
assert_rc "0b. default OFF allows subagent Monitor" 0 "$RC_DEF_MON"

echo "=== DENY: subagent parking (when .policy.workflowGuards.subagent_park=true) ==="

RC1=$(run_hook subagent-bg-denied "$SUBAGENT_BG")
assert_rc "1. subagent + Bash run_in_background:true -> DENIED" 2 "$RC1"

RC2=$(run_hook subagent-monitor-denied "$SUBAGENT_MONITOR")
assert_rc "2. subagent + Monitor -> DENIED" 2 "$RC2"

echo "=== ALLOW: the required non-vacuous controls ==="

RC3=$(run_hook main-bg-allowed "$MAIN_BG")
assert_rc "3. main-thread (no agent_id) + Bash run_in_background:true -> ALLOWED (parent asymmetry)" 0 "$RC3"

RC4=$(run_hook subagent-fg-allowed "$SUBAGENT_FG")
assert_rc "4. subagent + Bash WITHOUT run_in_background -> ALLOWED (deny is not vacuously broad)" 0 "$RC4"

echo "=== Deny message names the alternative (not a bare 'no') ==="

DENY_TEXT="$(combined_output subagent-bg-denied)"
assert_contains "5a. message says FOREGROUND" "FOREGROUND" "$DENY_TEXT"
assert_contains "5b. message names the 600000 ms timeout ceiling" "600000 ms" "$DENY_TEXT"
assert_contains "5c. message names scripts/quiet-run.sh for genuinely long work" "scripts/quiet-run.sh" "$DENY_TEXT"
assert_contains "5d. message says BOUNDED polls, never unbounded" "BOUNDED" "$DENY_TEXT"

for bad in 'true' '123' '{}' '""'; do
    RC_BAD=$(run_hook "subagent-malformed-id"         "{\"agent_id\":$bad,\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"x\",\"run_in_background\":true}}")
    assert_rc "6. malformed agent_id ($bad) -> ALLOWED (fail-open, not a subagent signal)" 0 "$RC_BAD"
done

echo "=== Red-before-green: SUBAGENT_PARK_GUARD_DISABLE=1 must un-deny the same payloads ==="

RC1_DISABLED=$(run_hook subagent-bg-disabled "$SUBAGENT_BG" SUBAGENT_PARK_GUARD_DISABLE=1)
assert_rc "red: kill switch allows the Bash run_in_background case (proves the test exercises the real gate)" 0 "$RC1_DISABLED"

RC2_DISABLED=$(run_hook subagent-monitor-disabled "$SUBAGENT_MONITOR" SUBAGENT_PARK_GUARD_DISABLE=1)
assert_rc "red: kill switch allows the Monitor case (proves the test exercises the real gate)" 0 "$RC2_DISABLED"

echo "=== Fail-open sanity (workflow nudge, not a security fence) ==="

RC_MALFORMED=$(printf 'not json' | env "$BASH_ABS" "$HOOK" >"$TMP/out-malformed" 2>"$TMP/err-malformed"; echo $?)
assert_rc "malformed JSON on stdin allows" 0 "$RC_MALFORMED"

RC_EMPTY=$(printf '' | env "$BASH_ABS" "$HOOK" >"$TMP/out-empty" 2>"$TMP/err-empty"; echo $?)
assert_rc "empty stdin allows" 0 "$RC_EMPTY"

STUB_NOJQ_DIR="$TMP/stub-no-jq"
mkdir -p "$STUB_NOJQ_DIR"
STUB_PATH_NO_JQ=$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r _d; do
    [ -n "$_d" ] || continue
    [ -x "$_d/jq" ] || [ -x "$_d/jq.exe" ] || printf '%s\n' "$_d"
done | tr '\n' ':')
RC_NOJQ=$(printf '%s' "$SUBAGENT_BG" | env PATH="$STUB_PATH_NO_JQ" "$BASH_ABS" "$HOOK" >"$TMP/out-nojq" 2>"$TMP/err-nojq"; echo $?)
assert_rc "jq absent allows (fail-open)" 0 "$RC_NOJQ"

echo "=== a missing workflow-guards.sh enforces ==="
NOLIB="$TMP/nolib/scripts/hooks"
mkdir -p "$NOLIB"
cp "$HOOK" "$NOLIB/"
cp -R "$(dirname "$HOOK")/lib" "$NOLIB/"
NOLIB_HOOK="$NOLIB/$(basename "$HOOK")"
RC_NOLIB=$(printf '%s' "$SUBAGENT_BG" | env HIMMEL_CONFIG_DIR="$TMP/none" "$BASH_ABS" "$NOLIB_HOOK" >"$TMP/out-nolib" 2>"$TMP/err-nolib"; echo $?)
assert_rc "missing workflow-guards.sh still denies subagent parking" 2 "$RC_NOLIB"

echo "=== the switch is asked only when a call would be denied ==="
cp -R "$SCRIPT_DIR/../lib" "$TMP/nolib/scripts/lib"
cat > "$TMP/nolib/scripts/lib/workflow-guards.sh" <<'EOF'
workflow_guard_enabled() {
    echo "asked $1" >> "$ASKED"
    [ "$ANSWER" != warn ] || echo "reminder" >&2
    [ "$ANSWER" = on ]
}
EOF
export ASKED="$TMP/asked"
ask_case() {
    local label="$1" answer="$2" want="$3" input="$4" rc=0 asked=0 text
    shift 4
    rm -f "$ASKED"
    printf '%s' "$input" | env ANSWER="$answer" "$@" "$BASH_ABS" "$NOLIB_HOOK" >"$TMP/out-ask" 2>"$TMP/err-ask" || rc=$?
    [ ! -e "$ASKED" ] || asked=$(grep -c . "$ASKED")
    text=silent
    if grep -q reminder "$TMP/err-ask"; then text=reminder; fi
    if grep -q "is DENIED here" "$TMP/err-ask" && grep -q '"permissionDecision":"deny"' "$TMP/out-ask"; then text=denial; fi
    if grep -q "jq not on PATH" "$TMP/err-ask"; then text=no-jq; fi
    [ "$text" != silent ] || [ ! -s "$TMP/err-ask" ] || text="other: $(cat "$TMP/err-ask")"
    [ "$text" = denial ] || [ ! -s "$TMP/out-ask" ] || text="$text and stdout"
    assert_rc "$label" "$want" "rc $rc, asked $asked, $text"
}
for answer in on off warn; do
    ask_case "$answer: a main session is not asked about" "$answer" "rc 0, asked 0, silent" "$MAIN_BG"
    ask_case "$answer: a foreground call is not asked about" "$answer" "rc 0, asked 0, silent" "$SUBAGENT_FG"
    ask_case "$answer: damaged input is not asked about" "$answer" "rc 0, asked 0, silent" "not json"
done
for call in "$SUBAGENT_BG" "$SUBAGENT_MONITOR"; do
    ask_case "on: parking is asked about and denied" on "rc 2, asked 1, denial" "$call"
    ask_case "off: parking is asked about and passes" off "rc 0, asked 1, silent" "$call"
    ask_case "warn: parking passes with the reminder" warn "rc 0, asked 1, reminder" "$call"
done
ask_case "on: without jq the call passes with the note" on "rc 0, asked 1, no-jq" "$SUBAGENT_BG" PATH="$STUB_PATH_NO_JQ"
ask_case "off: without jq the call passes silently" off "rc 0, asked 1, silent" "$SUBAGENT_BG" PATH="$STUB_PATH_NO_JQ"
echo 'if then' > "$TMP/nolib/scripts/lib/workflow-guards.sh"
damaged_case() {
    local label="$1" want="$2" rc=0 text=silent
    printf '%s' "$3" | LC_ALL=C "$BASH_ABS" "$NOLIB_HOOK" >"$TMP/out-ask" 2>"$TMP/err-ask" || rc=$?
    [ ! -s "$TMP/err-ask" ] || text="other: $(cat "$TMP/err-ask")"
    if grep -q "workflow-guards.sh: line 1: syntax error" "$TMP/err-ask"; then text="syntax error"; fi
    assert_rc "$label" "$want" "rc $rc, $text"
}
damaged_case "workflow-guards.sh with a syntax error is reported, a main session passes" "rc 0, syntax error" "$MAIN_BG"
damaged_case "workflow-guards.sh with a syntax error is reported, parking is denied" "rc 2, syntax error" "$SUBAGENT_BG"

echo ""
echo "$((pass + fail)) checks, $pass passed, $fail failed"
if [ "$fail" -eq 0 ]; then
    echo "SUMMARY: All block-subagent-park.sh cases passed."
    exit 0
else
    echo "SUMMARY: $fail case(s) failed."
    exit 1
fi
