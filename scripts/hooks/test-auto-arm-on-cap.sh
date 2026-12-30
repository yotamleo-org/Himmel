#!/usr/bin/env bash
# Smoke tests for scripts/hooks/auto-arm-on-cap.sh.
#
# The usage cache is stubbed via AUTO_ARM_CACHE. AUTO_ARM_BIN points at a
# recording stub throughout: the hook schedules nothing, so it must never run.
set -u -o pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/auto-arm-on-cap.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
unset ANTHROPIC_BASE_URL HERMES_ENGINE CODEX_ADAPTER CODEX_THREAD_ID
unset AUTO_ARM_DISABLE AUTO_ARM_THRESHOLD AUTO_ARM_CACHE AUTO_ARM_STATE_DIR
unset AUTO_ARM_CHECK_INTERVAL AUTO_ARM_MAX_CACHE_AGE
unset AUTO_ARM_STALE_ESCALATE_AGE AUTO_ARM_STALE_MIN_CHECKS AUTO_ARM_BIN
unset CLAUDE_CODE_ENTRYPOINT HIMMEL_ARMED_RELAUNCH
export HIMMEL_QUOTA_GAUGE_LEDGER="$TMP/quota-gauge.jsonl"

REAL_LEDGER="${HOME:-}/.himmel/quota-gauge.jsonl"
if [ -f "$REAL_LEDGER" ]; then REAL_LEDGER_BEFORE="$(wc -c < "$REAL_LEDGER" | tr -d ' ')"; else REAL_LEDGER_BEFORE="ABSENT"; fi

export HOME="$TMP/home"; mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-auto-arm-test"}}' > "$HOME/.claude.json"
IDLIB="$(cd "$(dirname "$0")" && pwd)/../lib/usage-cache-identity.sh"
# shellcheck source=../lib/usage-cache-identity.sh
# shellcheck disable=SC1091
. "$IDLIB"
ACCT="$(current_account_hash)"

pass=0
fail=0

assert_rc() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc (expected rc=$expected, got rc=$actual)"
        fail=$((fail+1))
    fi
}

assert_file() {
    local desc="$1" mode="$2" path="$3"
    local ok=0
    case "$mode" in
        present) [ -e "$path" ] && ok=1 ;;
        absent)  [ ! -e "$path" ] && ok=1 ;;
    esac
    if [ "$ok" = "1" ]; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc ($mode expected: $path)"
        fail=$((fail+1))
    fi
}

assert_grep() {
    local desc="$1" pattern="$2" file="$3"
    if [ -f "$file" ] && grep -q -- "$pattern" "$file"; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc (pattern '$pattern' not in $file)"
        fail=$((fail+1))
    fi
}

count_glob() {
    find "$1" -maxdepth 1 -name "$2" 2>/dev/null | wc -l | tr -d ' '
}

ARM_STUB="$TMP/arm-stub.sh"
ARM_LOG="$TMP/arm-calls.log"
cat > "$ARM_STUB" <<'EOF'
#!/usr/bin/env bash
echo "$@" >> "${ARM_LOG_PATH}"
exit "${ARM_STUB_RC:-0}"
EOF
chmod +x "$ARM_STUB"

write_cache() {
    local resets="${4:-2026-06-10T13:30:00+00:00}"
    cat > "$1" <<EOF
{"five_hour":{"utilization":$2,"resets_at":"$resets"},"seven_day":{"utilization":$3,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"$ACCT"}
EOF
}

HANDOVER_TEST_DIR="$TMP/handovers"
mkdir -p "$HANDOVER_TEST_DIR"
STDERR_LOG="$TMP/stderr.log"

run_hook() {
    AUTO_ARM_STATE_DIR="$1" AUTO_ARM_CACHE="$2" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" \
    CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
}

echo "Test 1: kill switch — AUTO_ARM_DISABLE=1 is a no-op"
S="$TMP/s1"; mkdir -p "$S"
C="$TMP/c1.json"; write_cache "$C" 99 99
AUTO_ARM_DISABLE=1 AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" HANDOVER_DIR="$HANDOVER_TEST_DIR" \
    bash "$HOOK" </dev/null >/dev/null 2>&1
assert_rc "disabled hook exits 0" 0 $?
assert_file "disabled hook touches no throttle marker" absent "$S/auto-arm-last-check"

echo "Test 1b: non-Claude lanes pass through before cache/throttle/arm work"
for spec in \
    "z.ai env:ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic" \
    "hermes env:HERMES_ENGINE=codex" \
    "codex adapter:CODEX_ADAPTER=1"
do
    desc=$(printf '%s' "$spec" | cut -d: -f1)
    assignment=$(printf '%s' "$spec" | cut -d: -f2-)
    S="$TMP/s1b-$(printf '%s' "$desc" | tr ' .' '--')"; mkdir -p "$S"
    C="$TMP/c1b-$(printf '%s' "$desc" | tr ' .' '--').json"; write_cache "$C" 99 99
    rm -f "$ARM_LOG" "$STDERR_LOG"
    env "$assignment" AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
        AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" HANDOVER_DIR="$HANDOVER_TEST_DIR" \
        CLAUDE_PROJECT_DIR="" bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
    assert_rc "$desc pass-through exits 0" 0 $?
    assert_file "$desc pass-through does not touch throttle marker" absent "$S/auto-arm-last-check"
    assert_grep "$desc pass-through emits lane note" "non-Claude lane" "$STDERR_LOG"
done

echo "Test 1d: z.ai host matching at Claude seven_day 100%"
for spec in \
    'real|https://api.z.ai/api/anthropic|0' \
    'bare-host|https://api.z.ai|0' \
    'query|https://evil.example/?api.z.ai|2' \
    'path|https://evil.example/api.z.ai|2' \
    'lookalike-host|https://api.z.ai.evil.example/api/anthropic|2' \
    'bare-lookalike|https://api.z.ai.evil.example|2' \
    'userinfo|https://api.z.ai@evil.example/|2'
do
    IFS='|' read -r desc base expected <<EOF
$spec
EOF
    S="$TMP/s1d-$desc"; mkdir -p "$S"
    C="$TMP/c1d-$desc.json"; write_cache "$C" 30 100
    H="$TMP/handovers1d-$desc"; mkdir -p "$H"
    rm -f "$ARM_LOG" "$STDERR_LOG"
    ANTHROPIC_BASE_URL="$base" \
        AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
        AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" HANDOVER_DIR="$H" \
        CLAUDE_PROJECT_DIR="" bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
    assert_rc "$desc z.ai selection" "$expected" $?
    if [ "$expected" = "0" ]; then
        assert_file "$desc skips throttle work" absent "$S/auto-arm-last-check"
        assert_grep "$desc emits z.ai lane note" 'ANTHROPIC_BASE_URL=api.z.ai' "$STDERR_LOG"
    else
        assert_file "$desc retains native throttle work" present "$S/auto-arm-last-check"
        assert_grep "$desc blocks with instructions" 'ACTION REQUIRED' "$STDERR_LOG"
    fi
done

echo "Test 2: below threshold — no block, throttle marker touched"
S="$TMP/s2"; mkdir -p "$S"
C="$TMP/c2.json"; write_cache "$C" 30 14
run_hook "$S" "$C"
assert_rc "below-threshold exits 0" 0 $?
assert_file "throttle marker written" present "$S/auto-arm-last-check"

echo "Test 3: throttle — fresh last-check short-circuits even above threshold"
S="$TMP/s3"; mkdir -p "$S"
touch "$S/auto-arm-last-check"
C="$TMP/c3.json"; write_cache "$C" 95 14
run_hook "$S" "$C"
assert_rc "throttled run exits 0" 0 $?

echo "Test 4: above threshold — snapshot written, blocks once with instructions"
S="$TMP/s4"; mkdir -p "$S"
C="$TMP/c4.json"; write_cache "$C" 95 14
run_hook "$S" "$C"
assert_rc "tripped run exits 2 (one-shot block)" 2 $?
snap_count=$(count_glob "$HANDOVER_TEST_DIR" 'auto-arm-status-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  exactly one status snapshot in handover root"
    pass=$((pass+1))
else
    echo "  FAIL  exactly one status snapshot in handover root (got $snap_count)"
    fail=$((fail+1))
fi
handover_arg=$(find "$HANDOVER_TEST_DIR" -maxdepth 1 -name 'auto-arm-status-*.md' | head -1)
assert_grep "snapshot has handover frontmatter" "type: handover" "$handover_arg"
assert_grep "snapshot names the utilization" "utilization at 95%" "$handover_arg"
assert_grep "block message says ACTION REQUIRED" "ACTION REQUIRED" "$STDERR_LOG"
assert_grep "block message says nothing resumes by itself" "No resume is scheduled" "$STDERR_LOG"
assert_grep "block message names the reset" "resets: 2026-06-10T13:30:00" "$STDERR_LOG"
fired=$(count_glob "$S" 'auto-arm-fired-*')
if [ "$fired" = "1" ]; then
    echo "  PASS  fired marker written"
    pass=$((pass+1))
else
    echo "  FAIL  fired marker written (got $fired)"
    fail=$((fail+1))
fi

echo "Test 5: one-shot — second run in same cap window is a quiet pass"
rm -f "$S/auto-arm-last-check"
run_hook "$S" "$C"
assert_rc "post-fire run exits 0" 0 $?

echo "Test 5b: NEW cap window (resets_at changed) re-fires"
rm -f "$S/auto-arm-last-check"
C5="$TMP/c5.json"; write_cache "$C5" 95 14 "2026-06-10T18:30:00+00:00"
run_hook "$S" "$C5"
assert_rc "new-window run exits 2 again" 2 $?
fired=$(count_glob "$S" 'auto-arm-fired-*')
if [ "$fired" = "2" ]; then
    echo "  PASS  distinct fired marker per cap window"
    pass=$((pass+1))
else
    echo "  FAIL  distinct fired marker per cap window (got $fired)"
    fail=$((fail+1))
fi

echo "Test 5c: one reset written three ways is one window"
S="$TMP/s5c"; mkdir -p "$S"
C="$TMP/c5c.json"
cat > "$C" <<EOF
{"five_hour":{"utilization":95,"resets_at":1781098200},"seven_day":{"utilization":14,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"$ACCT"}
EOF
run_hook "$S" "$C"
assert_rc "reset as an epoch blocks once" 2 $?
for form in "2026-06-10T13:30:00+00:00" "2026-06-10T13:29:59.812345+00:00"; do
    rm -f "$S/auto-arm-last-check"
    write_cache "$C" 95 14 "$form"
    run_hook "$S" "$C"
    assert_rc "the same reset as $form passes" 0 $?
done

echo "Test 6: stale cache — quiet no-op on the FIRST observation (below escalation count)"
S="$TMP/s6"; mkdir -p "$S"
C="$TMP/c6.json"; write_cache "$C" 95 14
if touch -d '@1' "$C" 2>/dev/null; then
    run_hook "$S" "$C"
    assert_rc "stale-cache run exits 0" 0 $?
else
    echo "  SKIP  touch -d unsupported on this platform"
fi


echo "Test 9: missing cache — quiet no-op"
S="$TMP/s9"; mkdir -p "$S"
run_hook "$S" "$TMP/does-not-exist.json"
assert_rc "missing-cache run exits 0" 0 $?

echo "Test 10: unparseable cache — quiet no-op"
S="$TMP/s10"; mkdir -p "$S"
C="$TMP/c10.json"; echo "not json {" > "$C"
run_hook "$S" "$C"
assert_rc "unparseable-cache run exits 0" 0 $?

echo "Test 11: schema drift — cache with NO parseable utilization is a quiet no-op (not 0%)"
S="$TMP/s11"; mkdir -p "$S"
C="$TMP/c11.json"
echo '{"five_hour":{"percent":99,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"percent":99},"account":"'"$ACCT"'"}' > "$C"
run_hook "$S" "$C"
assert_rc "schema-drift run exits 0 (unusable signal, not healthy)" 0 $?

echo "Test 12: seven_day as the binding window trips too"
S="$TMP/s12"; mkdir -p "$S"
C="$TMP/c12.json"; write_cache "$C" 30 100
run_hook "$S" "$C"
assert_rc "seven_day-bound run exits 2" 2 $?
assert_grep "block message names seven_day" "seven_day" "$STDERR_LOG"

echo "Test 13: boundary — utilization exactly at threshold trips (>=)"
S="$TMP/s13"; mkdir -p "$S"
C="$TMP/c13.json"; write_cache "$C" 90 14
run_hook "$S" "$C"
assert_rc "util==threshold run exits 2" 2 $?

echo "Test 13w: the week trips at 100 by default, not at 99; an out-of-range env keeps that"
S="$TMP/s13w"; mkdir -p "$S"
C="$TMP/c13w.json"; write_cache "$C" 30 99
run_hook "$S" "$C"
assert_rc "a 99% week does not trip by default" 0 $?
S="$TMP/s13x"; mkdir -p "$S"
AUTO_ARM_THRESHOLD=970 run_hook "$S" "$C"
assert_rc "a 99% week does not trip under a 970 typo" 0 $?
S="$TMP/s13y"; mkdir -p "$S"
C="$TMP/c13y.json"; write_cache "$C" 30 100
run_hook "$S" "$C"
assert_rc "a full week trips by default" 2 $?
assert_grep "the block names the week limit" "100% >= 100% on seven_day" "$STDERR_LOG"

echo "Test 13b:out-of-range AUTO_ARM_THRESHOLD falls back to 90 — 970 must still trip at 95%"
S="$TMP/s13b"; mkdir -p "$S"
C="$TMP/c13b.json"; write_cache "$C" 95 14
AUTO_ARM_THRESHOLD=970 run_hook "$S" "$C"
assert_rc "AUTO_ARM_THRESHOLD=970 falls back to 90 and trips at 95%" 2 $?
assert_grep "block message blocks (out-of-range threshold)" "ACTION REQUIRED" "$STDERR_LOG"

echo "Test 13c: control — in-range AUTO_ARM_THRESHOLD=97 is honoured (95% does NOT trip), so 13b fell back rather than clamped"
S="$TMP/s13c"; mkdir -p "$S"
C="$TMP/c13c.json"; write_cache "$C" 95 14
AUTO_ARM_THRESHOLD=97 run_hook "$S" "$C"
assert_rc "AUTO_ARM_THRESHOLD=97 does not trip at 95%" 0 $?

echo "Test 14: handover root unresolvable — snapshot falls back to state dir, block still fires"
S="$TMP/s14"; mkdir -p "$S"
C="$TMP/c14.json"; write_cache "$C" 95 14
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$TMP/no-such-root" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "fallback run still exits 2" 2 $?
snap_count=$(count_glob "$S" 'auto-arm-status-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  snapshot fell back to state dir"
    pass=$((pass+1))
else
    echo "  FAIL  snapshot fell back to state dir (got $snap_count)"
    fail=$((fail+1))
fi

echo "Test 16: missing py-armor lib (hook-relative AND project-dir fallback) — MALFUNCTION exit 1"
LIBLESS="$TMP/libless"; mkdir -p "$LIBLESS/hooks"
cp "$HOOK" "$LIBLESS/hooks/"
S="$TMP/s16"; mkdir -p "$S"
C="$TMP/c16.json"; write_cache "$C" 95 14
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="$TMP/no-such-projdir" \
    bash "$LIBLESS/hooks/auto-arm-on-cap.sh" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "missing-lib run exits 1 (MALFUNCTION, non-blocking)" 1 $?
assert_grep "missing lib surfaced as MALFUNCTION" "MALFUNCTION: cannot source py-armor.sh" "$STDERR_LOG"

echo "Test 16b: hook-relative lib missing but \$CLAUDE_PROJECT_DIR/scripts/lib fallback resolves — hook proceeds"
PROJ16="$TMP/proj16"; mkdir -p "$PROJ16/scripts/lib"
cp "$(dirname "$HOOK")/../lib/py-armor.sh" "$PROJ16/scripts/lib/"
S="$TMP/s16b"; mkdir -p "$S"
C="$TMP/c16b.json"; write_cache "$C" 30 14
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="$PROJ16" \
    bash "$LIBLESS/hooks/auto-arm-on-cap.sh" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "fallback-lib run exits 0 (below threshold, hook functional)" 0 $?
assert_file "throttle marker written (hook ran past the lib source)" present "$S/auto-arm-last-check"

if touch -d '@1' "$TMP/probe-touch" 2>/dev/null; then

echo "Test 17: wedged statusline — 3rd consecutive stale check blocks (utilization-independent)"
S="$TMP/s17"; mkdir -p "$S"
H17="$TMP/handovers17"; mkdir -p "$H17"
C="$TMP/c17.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
run_hook "$S" "$C"
assert_rc "1st stale check exits 0 (counting)" 0 $?
rm -f "$S/auto-arm-last-check"
run_hook "$S" "$C"
assert_rc "2nd stale check exits 0" 0 $?
rm -f "$S/auto-arm-last-check"
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$H17" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "3rd stale check escalates to exit 2 (one-shot block)" 2 $?
assert_grep "WARN names the wedge" "STATUSLINE WEDGED" "$STDERR_LOG"
assert_grep "WARN demands a handover" "ACTION REQUIRED" "$STDERR_LOG"
assert_grep "WARN says nothing resumes by itself" "No resume is scheduled" "$STDERR_LOG"
snap_count=$(count_glob "$H17" 'auto-arm-status-stale-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  status snapshot written to handover root"
    pass=$((pass+1))
else
    echo "  FAIL  status snapshot written to handover root (got $snap_count)"
    fail=$((fail+1))
fi
stale_markers=$(count_glob "$S" 'auto-arm-stale-escalated-*')
if [ "$stale_markers" = "1" ]; then
    echo "  PASS  escalated marker written (one-shot per wedge)"
    pass=$((pass+1))
else
    echo "  FAIL  escalated marker written (got $stale_markers)"
    fail=$((fail+1))
fi

echo "Test 17b: 4th check after escalation (no session_id) — no second block, dedup skip is VISIBLE (exit 1, shared-notice note)"
rm -f "$S/auto-arm-last-check"
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$H17" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "post-escalation nosession check exits 1 (visible dedup skip)" 1 $?
assert_grep "skip names the shared wind-down notice" "sharing one wind-down notice" "$STDERR_LOG"
if grep -q "STATUSLINE WEDGED" "$STDERR_LOG"; then
    echo "  FAIL  exit-2 block text repeated on a post-escalation check"
    fail=$((fail+1))
else
    echo "  PASS  exit-2 block text not repeated on a post-escalation check"
    pass=$((pass+1))
fi


echo "Test 21: a fresh cache breaks the stale streak (counter resets)"
S="$TMP/s21"; mkdir -p "$S"
CS="$TMP/c21-stale.json"; write_cache "$CS" 30 14
touch -d '@1' "$CS"
CF="$TMP/c21-fresh.json"; write_cache "$CF" 30 14
run_hook "$S" "$CS"; rm -f "$S/auto-arm-last-check"
run_hook "$S" "$CS"; rm -f "$S/auto-arm-last-check"
assert_file "streak counted across 2 stale checks" present "$S/auto-arm-stale-count"
run_hook "$S" "$CF"; rm -f "$S/auto-arm-last-check"
assert_file "fresh cache clears the stale counter" absent "$S/auto-arm-stale-count"
run_hook "$S" "$CS"; rm -f "$S/auto-arm-last-check"
run_hook "$S" "$CS"
assert_rc "2 stale checks after a fresh one stay below the count bound" 0 $?

echo "Test 22: per-SESSION one-shot — a second session under the SAME wedge gets its own block"
S="$TMP/s22"; mkdir -p "$S"
C="$TMP/c22.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
run_hook_sid() {
    printf '{"session_id":"%s"}\n' "$3" | \
    AUTO_ARM_STATE_DIR="$1" AUTO_ARM_CACHE="$2" AUTO_ARM_STALE_MIN_CHECKS=1 \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" ARM_STUB_RC="${4:-0}" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
}
run_hook_sid "$S" "$C" "session-alpha-0001"
assert_rc "session A escalates (exit 2)" 2 $?
rm -f "$S/auto-arm-last-check"
run_hook_sid "$S" "$C" "session-alpha-0001"
assert_rc "session A re-check — one-shot held (exit 0)" 0 $?
rm -f "$S/auto-arm-last-check"
run_hook_sid "$S" "$C" "session-beta-0002"
assert_rc "session B under the same wedge gets its own block" 2 $?
stale_markers=$(count_glob "$S" 'auto-arm-stale-escalated-*')
if [ "$stale_markers" = "2" ]; then
    echo "  PASS  distinct escalated marker per session"
    pass=$((pass+1))
else
    echo "  FAIL  distinct escalated marker per session (got $stale_markers)"
    fail=$((fail+1))
fi
rm -f "$S/auto-arm-last-check"
run_hook_sid "$S" "$C" "session-beta-0002"
assert_rc "session B re-check — one-shot held (exit 0)" 0 $?


echo "Test 24: burst of tool calls WITHOUT clearing the throttle — counter stays at 1, no escalation"
S="$TMP/s24"; mkdir -p "$S"
C="$TMP/c24.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
run_hook "$S" "$C"
run_hook "$S" "$C"
run_hook "$S" "$C"
run_hook "$S" "$C"
assert_rc "burst run exits 0 (throttled)" 0 $?
count_val=$(cat "$S/auto-arm-stale-count" 2>/dev/null || echo missing)
if [ "$count_val" = "1" ]; then
    echo "  PASS  throttled burst does not inflate the stale counter (stays 1)"
    pass=$((pass+1))
else
    echo "  FAIL  throttled burst does not inflate the stale counter (got '$count_val')"
    fail=$((fail+1))
fi

echo "Test 25: unpersistable stale counter — loud WARN + immediate escalation (no silent stuck-at-1)"
S="$TMP/s25"; mkdir -p "$S"
C="$TMP/c25.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
mkdir -p "$S/auto-arm-stale-count"
run_hook "$S" "$C"
assert_rc "counter-unpersistable run escalates immediately (exit 2)" 2 $?
assert_grep "WARN names the unpersistable counter" "cannot persist stale counter" "$STDERR_LOG"

echo "Test 26: unpersistable one-shot marker — block downgrades to exit 1 (never a block loop)"
S="$TMP/s26"; mkdir -p "$S"
C="$TMP/c26.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
mkdir -p "$S/auto-arm-stale-escalated-1-nosession"
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" AUTO_ARM_STALE_MIN_CHECKS=1 \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "marker-unpersistable escalation exits 1 (visible, non-blocking)" 1 $?
assert_grep "warn says the marker is UNWRITABLE" "UNWRITABLE" "$STDERR_LOG"
if grep -q "fires once" "$STDERR_LOG"; then
    echo "  FAIL  message must not promise a one-shot it cannot keep"
    fail=$((fail+1))
else
    echo "  PASS  message does not promise a one-shot it cannot keep"
    pass=$((pass+1))
fi
rm -f "$S/auto-arm-last-check"
AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" AUTO_ARM_STALE_MIN_CHECKS=1 \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "next check repeats the visible warn (exit 1), never an exit-2 loop" 1 $?

echo "Test 27: sid temp file — per-process, deleted after the read, orphans swept by the hygiene glob"
S="$TMP/s27"; mkdir -p "$S"
C="$TMP/c27.json"; write_cache "$C" 30 14
touch -d '@1' "$C"
touch "$S/auto-arm-sid-out" "$S/auto-arm-sid-out.99999"
touch -d '@1' "$S/auto-arm-sid-out" "$S/auto-arm-sid-out.99999"
run_hook_sid "$S" "$C" "session-gamma-0003"
assert_rc "escalation run exits 2" 2 $?
assert_file "orphaned bare sid temp file swept" absent "$S/auto-arm-sid-out"
assert_file "orphaned per-PID sid temp file swept" absent "$S/auto-arm-sid-out.99999"
sid_left=$(count_glob "$S" 'auto-arm-sid-out*')
if [ "$sid_left" = "0" ]; then
    echo "  PASS  sid temp file deleted after the read (no residue in state dir)"
    pass=$((pass+1))
else
    echo "  FAIL  sid temp file deleted after the read (got $sid_left left)"
    fail=$((fail+1))
fi


else
    echo "  SKIP  Tests 17-27 (touch -d unsupported on this platform)"
fi

echo "Test 29: both snapshot dirs unwritable — mktemp fallback; the block survives"
S29="$TMP/s29"; mkdir -p "$S29"
C="$TMP/c29.json"; write_cache "$C" 95 14
mkdir -p "$S29/auto-arm-status-five_hour-2026-06-10T13-30-00-00-00-nosession.md"
AUTO_ARM_STATE_DIR="$S29" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$TMP/handovers29-no-such-dir" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "T29 mktemp fallback: the block still fires" 2 $?

echo "Test 30: null utilization on one window, other below threshold — warn + quiet no-op (below threshold)"
S="$TMP/s30"; mkdir -p "$S"
C="$TMP/c30.json"
printf '{"five_hour":{"utilization":null,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"utilization":30,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"%s"}' "$ACCT" > "$C"
run_hook "$S" "$C"
assert_rc "null-one-below-threshold exits 0 (no block)" 0 $?
if grep -q "null" "$STDERR_LOG" 2>/dev/null; then
    echo "  PASS  null-window warning surfaced on stderr"
    pass=$((pass+1))
else
    echo "  FAIL  null-window warning not surfaced on stderr"
    fail=$((fail+1))
fi

echo "Test 31: null utilization on one window, other above threshold — warn + still block"
S="$TMP/s31"; mkdir -p "$S"
C="$TMP/c31.json"
printf '{"five_hour":{"utilization":null,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"utilization":100,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"%s"}' "$ACCT" > "$C"
run_hook "$S" "$C"
assert_rc "null-one-above-threshold still trips (exits 2)" 2 $?
if grep -q "null" "$STDERR_LOG" 2>/dev/null; then
    echo "  PASS  null-window warning surfaced alongside trip"
    pass=$((pass+1))
else
    echo "  FAIL  null-window warning not surfaced alongside trip"
    fail=$((fail+1))
fi

echo "Test 32: BOTH windows null — MALFUNCTION exit 1, NOT quiet no-op"
S="$TMP/s32"; mkdir -p "$S"
C="$TMP/c32.json"
printf '{"five_hour":{"utilization":null,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"utilization":null,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"%s"}' "$ACCT" > "$C"
run_hook "$S" "$C"
assert_rc "both-null exits 1 (MALFUNCTION, not silent)" 1 $?
assert_grep "MALFUNCTION surfaced for all-null cache" "MALFUNCTION" "$STDERR_LOG"

LEAKED_TS=1782696700

echo "Test 33: leaked-timestamp utilization on five_hour, seven_day normal (the 2026-06-29 incident) — UNKNOWN, no spurious block"
S="$TMP/s33"; mkdir -p "$S"
C="$TMP/c33.json"; write_cache "$C" "$LEAKED_TS" 47
run_hook "$S" "$C"
assert_rc "out-of-range five_hour does not trip (exits 0)" 0 $?
assert_grep "out-of-range warning surfaced on stderr" "out of plausible range" "$STDERR_LOG"

echo "Test 34: out-of-range on five_hour but seven_day genuinely above threshold — still blocks on the good window"
S="$TMP/s34"; mkdir -p "$S"
C="$TMP/c34.json"; write_cache "$C" "$LEAKED_TS" 100
run_hook "$S" "$C"
assert_rc "real seven_day cap still trips despite garbage five_hour (exits 2)" 2 $?
assert_grep "block names seven_day as the binding window" "seven_day" "$STDERR_LOG"

echo "Test 35: BOTH windows out-of-range — MALFUNCTION exit 1, NOT a spurious block, NOT a silent no-op"
S="$TMP/s35"; mkdir -p "$S"
C="$TMP/c35.json"; write_cache "$C" "$LEAKED_TS" "$LEAKED_TS"
run_hook "$S" "$C"
assert_rc "all-out-of-range exits 1 (MALFUNCTION, not silent)" 1 $?
assert_grep "MALFUNCTION surfaced for all-out-of-range cache" "MALFUNCTION" "$STDERR_LOG"

echo "Test 36: negative utilization is also out-of-range — treated as UNKNOWN"
S="$TMP/s36"; mkdir -p "$S"
C="$TMP/c36.json"; write_cache "$C" -5 30
run_hook "$S" "$C"
assert_rc "negative five_hour does not trip (exits 0)" 0 $?
assert_grep "negative value travels the out-of-range warn path" "out of plausible range" "$STDERR_LOG"

echo "Test 37: utilization exactly at SANITY_MAX (1000) is IN range — still a real cap, trips"
S="$TMP/s37"; mkdir -p "$S"
C="$TMP/c37.json"; write_cache "$C" 1000 30
run_hook "$S" "$C"
assert_rc "util==SANITY_MAX trips (exits 2)" 2 $?

echo "Test 38: utilization just over SANITY_MAX (1001) — out-of-range, treated as UNKNOWN"
S="$TMP/s38"; mkdir -p "$S"
C="$TMP/c38.json"; write_cache "$C" 1001 30
run_hook "$S" "$C"
assert_rc "util just over the ceiling does not trip (exits 0)" 0 $?
assert_grep "over-ceiling warning surfaced on stderr" "out of plausible range" "$STDERR_LOG"

echo "Test 39: a legitimate over-100 overage reading (150) stays valid — trips (design intent of SANITY_MAX>100)"
S="$TMP/s39"; mkdir -p "$S"
C="$TMP/c39.json"; write_cache "$C" 150 30
run_hook "$S" "$C"
assert_rc "real over-100 overage still trips (exits 2)" 2 $?

echo "Test 39b: account-mismatched cache -- quiet no-op (fail-open, no block)"
S="$TMP/s39b"; mkdir -p "$S"
C="$TMP/c39b.json"; write_cache "$C" 99 99
HOME_B="$TMP/home-b"; mkdir -p "$HOME_B"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-auto-arm-DIFFERENT"}}' > "$HOME_B/.claude.json"
HOME="$HOME_B" AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$C" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" </dev/null >/dev/null 2>"$STDERR_LOG"
assert_rc "account-mismatched cache run exits 0" 0 $?

LIFT_NOW="$(date +%s)"
LIFT_RESET="$(date -u -d "@$((LIFT_NOW + 259200))" +%Y-%m-%dT%H:%M:%S+00:00 2>/dev/null || date -u -r "$((LIFT_NOW + 259200))" +%Y-%m-%dT%H:%M:%S+00:00 2>/dev/null)"
if [ -z "$LIFT_RESET" ]; then
    echo "FATAL: could not build the lift fixture reset stamp (neither GNU nor BSD date form worked)" >&2
    exit 1
fi
LIFT_FILE="$TMP/lift-fixture.json"
unset CADENCE_USAGE_MAX_PCT USAGE_LIFT_FILE

write_lift_cache() {
    cat > "$1" <<EOF2
{"five_hour":{"utilization":$2,"resets_at":"$LIFT_RESET"},"seven_day":{"utilization":$3,"resets_at":"$LIFT_RESET"},"account":"$ACCT"}
EOF2
}

write_lift() {
    local by=''
    [ -n "${4:-}" ] && by=",\"set_by\":\"$4\""
    printf '{"window":"seven_day","until":%s,"account":"%s","standing":%s%s}\n' "$1" "$2" "$3" "$by" > "$LIFT_FILE"
    chmod 600 "$LIFT_FILE"
}

lift_case() {
    local label="$1" fh="$2" sd="$3" want_rc="$4" S C
    S="$TMP/s4948-$label"; mkdir -p "$S"
    C="$TMP/c4948-$label.json"; write_lift_cache "$C" "$fh" "$sd"
    USAGE_LIFT_FILE="$LIFT_FILE" AUTO_ARM_THRESHOLD=97 run_hook "$S" "$C"
    assert_rc "$label: exit code" "$want_rc" $?
}

echo "Test 51: valid lift at seven_day 97 with threshold 97 — NO block"
write_lift "$((LIFT_NOW + 100000))" "$ACCT" false
lift_case lift-valid-97 9 97 0

echo "Test 52: valid lift, seven_day 100 — blocks (a lift never spends past 100)"
lift_case lift-valid-100 9 100 2

echo "Test 53: expired lift at 97 — blocks (today's threshold)"
write_lift "$((LIFT_NOW - 100))" "$ACCT" false
lift_case lift-expired-97 9 97 2

echo "Test 54: account-mismatched lift at 97 — blocks"
write_lift "$((LIFT_NOW + 100000))" "0123456789abcdef" false
lift_case lift-account-97 9 97 2

echo "Test 55: no lift file at 97 — blocks"
rm -f "$LIFT_FILE"
lift_case lift-none-97 9 97 2

echo "Test 56: unreadable (malformed) lift at 97 — fail-open to today's behaviour, arms"
printf 'not json{' > "$LIFT_FILE"; chmod 600 "$LIFT_FILE"
lift_case lift-garbage-97 9 97 2

echo "Test 57: window lift does NOT lift five_hour — five_hour 97 still blocks"
write_lift "$((LIFT_NOW + 100000))" "$ACCT" false
lift_case lift-window-fh97 97 20 2

echo "Test 58: standing lift spends five_hour to 100 too — five_hour 97 does not block"
write_lift "$((LIFT_NOW + 100000))" "$ACCT" true
lift_case lift-standing-fh97 97 20 0

echo "Test 58b: standing lift set on another account by this user follows — five_hour 97 does not block"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-a"}}' > "$TMP/follow-origin.json"
write_lift "$((LIFT_NOW + 100000))" "$(current_account_hash "$TMP/follow-origin.json")" true "$(id -un)"
lift_case lift-followed-fh97 97 20 0

echo "Test 59: standing lift with explicit CADENCE_USAGE_MAX_PCT keeps five_hour at the threshold — blocks"
S="$TMP/s4948-explicit"; mkdir -p "$S"
C="$TMP/c4948-explicit.json"; write_lift_cache "$C" 97 20
CADENCE_USAGE_MAX_PCT=90 USAGE_LIFT_FILE="$LIFT_FILE" AUTO_ARM_THRESHOLD=97 run_hook "$S" "$C"
assert_rc "explicit CADENCE_USAGE_MAX_PCT: five_hour 97 trips (exit 2)" 2 $?

echo "Test 59b: standing lift with explicit CADENCE_USAGE_MAX_PCT keeps five_hour at the threshold — blocks"
S="$TMP/s4948-explicit-usage"; mkdir -p "$S"
C="$TMP/c4948-explicit-usage.json"; write_lift_cache "$C" 97 20
CADENCE_USAGE_MAX_PCT=90 USAGE_LIFT_FILE="$LIFT_FILE" AUTO_ARM_THRESHOLD=97 run_hook "$S" "$C"
assert_rc "explicit CADENCE_USAGE_MAX_PCT: five_hour 97 trips (exit 2)" 2 $?

echo "Test 40: quota-gauge ledger isolation -- real ~/.himmel/quota-gauge.jsonl untouched"
if [ -f "$REAL_LEDGER" ]; then REAL_LEDGER_AFTER="$(wc -c < "$REAL_LEDGER" | tr -d ' ')"; else REAL_LEDGER_AFTER="ABSENT"; fi
if [ "$REAL_LEDGER_BEFORE" = "$REAL_LEDGER_AFTER" ]; then
    echo "  PASS  real quota-gauge ledger untouched (no leak): $REAL_LEDGER_BEFORE"
    pass=$((pass+1))
else
    echo "  FAIL  real quota-gauge ledger LEAKED (before=$REAL_LEDGER_BEFORE after=$REAL_LEDGER_AFTER)"
    fail=$((fail+1))
fi

echo "Test 41: isolated ledger received writes -- leak-guard was actually exercised"
if [ -s "$HIMMEL_QUOTA_GAUGE_LEDGER" ]; then
    echo "  PASS  isolated ledger got writes: $(wc -c < "$HIMMEL_QUOTA_GAUGE_LEDGER" | tr -d ' ') bytes"
    pass=$((pass+1))
else
    echo "  FAIL  isolated ledger EMPTY -- write path never exercised (Test 40 vacuous)"
    fail=$((fail+1))
fi

echo "Test 60: T3 Code thread near the cap -- nothing is scheduled, one line says T3 resumes it"
S="$TMP/s-t3-60"; mkdir -p "$S"
C="$TMP/c-t3-60.json"; write_cache "$C" 99 10
rm -f "$TMP/arm-calls.log"
CLAUDE_CODE_ENTRYPOINT=t3-code run_hook "$S" "$C"
assert_rc "T3 trip blocks once (exit 2)" 2 $?
assert_file "T3 trip starts no terminal Claude" absent "$TMP/arm-calls.log"
assert_grep "T3 trip says T3 resumes the thread" "Resume after usage limits" "$STDERR_LOG"
assert_grep "T3 trip says nothing resumes while the setting is off" "while it is off, nothing resumes this thread" "$STDERR_LOG"
assert_grep "T3 trip says the refused call may be sent again" "refused once; send it again" "$STDERR_LOG"
rc=0; grep -q 'schedule_task' "$STDERR_LOG" || rc=$?
assert_rc "T3 trip asks for no scheduled task" 1 "$rc"
CLAUDE_CODE_ENTRYPOINT=t3-code AUTO_ARM_CHECK_INTERVAL=0 run_hook "$S" "$C"
assert_rc "T3 second call in the window passes" 0 $?

echo "Test 61: T3 Code thread, frozen usage cache -- nothing is scheduled"
S="$TMP/s-t3-61"; mkdir -p "$S"
C="$TMP/c-t3-61.json"; write_cache "$C" 10 10
touch -t 202601010000 "$C"
rm -f "$TMP/arm-calls.log"
CLAUDE_CODE_ENTRYPOINT=t3-code AUTO_ARM_STALE_MIN_CHECKS=1 run_hook "$S" "$C"
assert_rc "T3 wedged cache blocks once (exit 2)" 2 $?
assert_file "T3 wedged cache starts no terminal Claude" absent "$TMP/arm-calls.log"
assert_grep "T3 wedged cache says T3 resumes the thread" "Resume after usage limits" "$STDERR_LOG"
rc=0; grep -q 'schedule_task' "$STDERR_LOG" || rc=$?
assert_rc "T3 wedged cache asks for no scheduled task" 1 "$rc"
CLAUDE_CODE_ENTRYPOINT=t3-code AUTO_ARM_STALE_MIN_CHECKS=1 AUTO_ARM_CHECK_INTERVAL=0 run_hook "$S" "$C"
assert_rc "T3 wedged cache then stops blocking (no session id: rc 1)" 1 $?

echo "Test 62: a relaunch queued before the update with an inherited T3 marker gets the terminal block"
S="$TMP/s-t3-62"; mkdir -p "$S"
C="$TMP/c-t3-62.json"; write_cache "$C" 99 10
CLAUDE_CODE_ENTRYPOINT=t3-code HIMMEL_ARMED_RELAUNCH=1 run_hook "$S" "$C"
assert_rc "queued relaunch blocks once (exit 2)" 2 $?
assert_grep "queued relaunch is told nothing is scheduled" "No resume is scheduled" "$STDERR_LOG"

echo "Test: no resume is scheduled -- the arm stub every run above was handed never ran"
assert_file "the hook runs no arm script" absent "$TMP/arm-calls.log"
echo
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
