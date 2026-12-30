#!/usr/bin/env bash
# Smoke tests for scripts/hooks/auto-arm-on-subagent-cap.sh.
#
# Each test feeds a PostToolUse JSON payload on stdin.
set -u -o pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/auto-arm-on-subagent-cap.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_CODE_ENTRYPOINT HIMMEL_ARMED_RELAUNCH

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
    if [ -f "$file" ] && LC_ALL=C grep -qF -- "$pattern" "$file"; then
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

HANDOVER_TEST_DIR="$TMP/handovers"
mkdir -p "$HANDOVER_TEST_DIR"
STDERR_LOG="$TMP/stderr.log"

run_hook() {
    printf '%s\n' "$2" | \
    AUTO_ARM_STATE_DIR="$1" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" \
    CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
}

run_hook_sid() {
    local payload
    payload=$(printf '{"session_id":"%s","tool_name":"Agent","tool_response":{"type":"tool_result","content":"%s"}}' "$2" "$3")
    printf '%s\n' "$payload" | \
    AUTO_ARM_STATE_DIR="$1" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" ARM_STUB_RC="${4:-0}" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" \
    CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
}

cap_payload() {
    local sid="${1:-sess-001}"
    printf '{"session_id":"%s","tool_name":"Agent","tool_response":{"type":"tool_result","content":"You have hit your session limit. Try again after 2026-06-10T18:00:00Z."}}' "$sid"
}

echo "Test 1: kill switch AUTO_ARM_DISABLE=1 — quiet no-op regardless of cap sentinel"
S="$TMP/s1"; mkdir -p "$S"
printf '%s\n' "$(cap_payload 'sid-001')" | \
    AUTO_ARM_DISABLE=1 \
    AUTO_ARM_STATE_DIR="$S" AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "disabled hook exits 0" 0 $?

echo "Test 1b: AUTO_ARM_SUBAGENT_DISABLE=1 — hook-only kill switch"
printf '%s\n' "$(cap_payload 'sid-001b')" | \
    AUTO_ARM_SUBAGENT_DISABLE=1 \
    AUTO_ARM_STATE_DIR="$S" AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "subagent-disable exits 0" 0 $?

echo "Test 1c: disabled hook drains a large stdin payload without SIGPIPE'ing the writer"
big_payload=$(printf '%*s' 500000 '' | tr ' ' 'x')
printf '%s\n' "$big_payload" | \
    AUTO_ARM_DISABLE=1 \
    AUTO_ARM_STATE_DIR="$S" AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "disabled hook drains large stdin, no SIGPIPE" 0 $?

echo "Test 1d: subagent-disable drains a large stdin payload without SIGPIPE"
printf '%s\n' "$big_payload" | \
    AUTO_ARM_SUBAGENT_DISABLE=1 \
    AUTO_ARM_STATE_DIR="$S" AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "subagent-disable drains large stdin, no SIGPIPE" 0 $?

echo "Test 2: non-Agent tool — quiet no-op"
S="$TMP/s2"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-002","tool_name":"Bash","tool_response":{"type":"tool_result","content":"You have hit your session limit"}}'
assert_rc "non-Agent tool exits 0" 0 $?

echo "Test 3: Agent tool result WITHOUT cap sentinel — quiet no-op"
S="$TMP/s3"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-003","tool_name":"Agent","tool_response":{"type":"tool_result","content":"Task completed successfully. All tests passed."}}'
assert_rc "no-sentinel run exits 0" 0 $?

echo "Test 4: primary sentinel 'You have hit your session limit' — one-shot block"
S="$TMP/s4"; mkdir -p "$S"
run_hook "$S" "$(cap_payload 'sid-004')"
assert_rc "primary-sentinel run exits 2 (one-shot block)" 2 $?
snap_count=$(count_glob "$HANDOVER_TEST_DIR" 'auto-arm-status-sub-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  exactly one status snapshot in handover root"
    pass=$((pass+1))
else
    echo "  FAIL  exactly one status snapshot in handover root (got $snap_count)"
    fail=$((fail+1))
fi
handover_arg=$(find "$HANDOVER_TEST_DIR" -maxdepth 1 -name 'auto-arm-status-sub-*.md' | head -1)
assert_grep "snapshot has handover frontmatter" "type: handover" "$handover_arg"
assert_grep "snapshot names the hook" "auto-arm-on-subagent-cap hook" "$handover_arg"
assert_grep "stderr ACTION REQUIRED" "ACTION REQUIRED" "$STDERR_LOG"
assert_grep "stderr says nothing resumes by itself" "No resume is scheduled" "$STDERR_LOG"
fired=$(count_glob "$S" 'auto-arm-fired-sub-*')
if [ "$fired" = "1" ]; then
    echo "  PASS  fired marker written"
    pass=$((pass+1))
else
    echo "  FAIL  fired marker written (got $fired)"
    fail=$((fail+1))
fi

echo "Test 5: one-shot — second Agent result in same session is a quiet pass"
run_hook "$S" "$(cap_payload 'sid-004')"
assert_rc "post-fire run exits 0 (one-shot held)" 0 $?

echo "Test 6: alternate sentinel 'usage limit reached' — blocks"
S="$TMP/s6"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-006","tool_name":"Agent","tool_response":{"type":"tool_result","content":"Claude usage limit reached. Please try again later."}}'
assert_rc "usage-limit-reached sentinel exits 2" 2 $?

echo "Test 7: legitimate result text DISCUSSING Claude usage limits — no false positive"
S="$TMP/s7"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-007","tool_name":"Agent","tool_response":{"type":"tool_result","content":"Research summary: the Claude usage limit on the Pro tier resets every 5 hours; plan capacity accordingly."}}'
assert_rc "discussion of usage limits exits 0 (no spurious block)" 0 $?

echo "Test 8: case-insensitive sentinel match (UPPERCASE)"
S="$TMP/s8"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-008","tool_name":"Agent","tool_response":{"type":"tool_result","content":"YOU HAVE HIT YOUR SESSION LIMIT"}}'
assert_rc "uppercase sentinel exits 2" 2 $?

echo "Test 9: content as JSON array (list of content blocks) — sentinel still detected"
S="$TMP/s9"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-009","tool_name":"Agent","tool_response":{"type":"tool_result","content":[{"type":"text","text":"You have hit your session limit. Try again after reset."}]}}'
assert_rc "array-content sentinel exits 2" 2 $?


echo "Test 13: empty stdin — quiet no-op (not a hook invocation)"
S="$TMP/s13"; mkdir -p "$S"
printf '' | \
    AUTO_ARM_STATE_DIR="$S" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "empty-stdin exits 0" 0 $?

echo "Test 14: malformed JSON payload — quiet no-op (fail-open)"
S="$TMP/s14"; mkdir -p "$S"
run_hook "$S" 'not json {'
assert_rc "malformed-json exits 0 (fail-open)" 0 $?

echo "Test 15: missing py-armor lib — MALFUNCTION exit 1 (non-blocking)"
LIBLESS="$TMP/libless"; mkdir -p "$LIBLESS/hooks"
cp "$HOOK" "$LIBLESS/hooks/"
S="$TMP/s15"; mkdir -p "$S"
printf '%s\n' "$(cap_payload 'sid-015')" | \
    AUTO_ARM_STATE_DIR="$S" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$HANDOVER_TEST_DIR" CLAUDE_PROJECT_DIR="$TMP/no-such-projdir" \
    bash "$LIBLESS/hooks/auto-arm-on-subagent-cap.sh" >/dev/null 2>"$STDERR_LOG"
assert_rc "missing-lib exits 1 (MALFUNCTION, non-blocking)" 1 $?
assert_grep "missing lib surfaced as MALFUNCTION" "MALFUNCTION: cannot source py-armor.sh" "$STDERR_LOG"

echo "Test 16: per-session one-shot — different session under same marker key gets its own block"
S="$TMP/s16"; mkdir -p "$S"
run_hook_sid "$S" "session-alpha" "You have hit your session limit"
assert_rc "session A gets the block (exit 2)" 2 $?
run_hook_sid "$S" "session-alpha" "You have hit your session limit"
assert_rc "session A re-check held (exit 0)" 0 $?
run_hook_sid "$S" "session-beta0" "You have hit your session limit"
assert_rc "session B gets its own block (exit 2)" 2 $?
fired=$(count_glob "$S" 'auto-arm-fired-sub-*')
if [ "$fired" = "2" ]; then
    echo "  PASS  distinct fired markers for session A and B"
    pass=$((pass+1))
else
    echo "  FAIL  distinct fired markers for session A and B (got $fired)"
    fail=$((fail+1))
fi

echo "Test 17: handover root unresolvable — snapshot falls back to state dir, block still fires"
S="$TMP/s17"; mkdir -p "$S"
printf '%s\n' "$(cap_payload 'sid-017')" | \
    AUTO_ARM_STATE_DIR="$S" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$TMP/no-such-root" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "fallback run still exits 2" 2 $?
snap_count=$(count_glob "$S" 'auto-arm-status-sub-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  snapshot fell back to state dir"
    pass=$((pass+1))
else
    echo "  FAIL  snapshot fell back to state dir (got $snap_count)"
    fail=$((fail+1))
fi

echo "Test 18: acceptance scenario — low usage cache + Agent result carries sentinel"
S="$TMP/s18"; mkdir -p "$S"
H18="$TMP/handovers18"; mkdir -p "$H18"
LOW_CACHE="$TMP/c18-low.json"
cat > "$LOW_CACHE" <<'CEOF'
{"five_hour":{"utilization":15,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"utilization":10,"resets_at":"2026-06-13T09:00:00+00:00"}}
CEOF
printf '%s\n' "$(cap_payload 'sid-018')" | \
    AUTO_ARM_STATE_DIR="$S" AUTO_ARM_CACHE="$LOW_CACHE" \
    AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
    HANDOVER_DIR="$H18" CLAUDE_PROJECT_DIR="" \
    bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
assert_rc "acceptance: subagent-cap blocks despite low cache (exits 2)" 2 $?
snap_count=$(count_glob "$H18" 'auto-arm-status-sub-*.md')
if [ "$snap_count" = "1" ]; then
    echo "  PASS  acceptance: snapshot written to handover root"
    pass=$((pass+1))
else
    echo "  FAIL  acceptance: snapshot written to handover root (got $snap_count)"
    fail=$((fail+1))
fi
handover_arg=$(find "$H18" -maxdepth 1 -name 'auto-arm-status-sub-*.md' | head -1)
assert_grep "acceptance: snapshot frontmatter type" "type: handover" "$handover_arg"
assert_grep "acceptance: snapshot credits the hook" "auto-arm-on-subagent-cap hook" "$handover_arg"

echo "Test 19: sentinel inside double quotes — no false positive"
S="$TMP/s19"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-019","tool_name":"Agent","tool_response":{"type":"tool_result","content":"The hook fires on \"You have hit your session limit\" in the result text."}}'
assert_rc "double-quoted sentinel exits 0 (no false positive)" 0 $?

echo "Test 20: sentinel inside backticks — no false positive"
S="$TMP/s20"; mkdir -p "$S"
# shellcheck disable=SC2016  # literal backticks inside the JSON payload — no expansion wanted
run_hook "$S" "$(printf '{"session_id":"sid-020","tool_name":"Agent","tool_response":{"type":"tool_result","content":"Detection sentinels: `You have hit your session limit` and `usage limit reached`"}}')"
assert_rc "backtick-quoted sentinel exits 0 (no false positive)" 0 $?

echo "Test 21: genuine unquoted sentinel — still fires (regression guard)"
S="$TMP/s21"; mkdir -p "$S"
run_hook "$S" '{"session_id":"sid-021","tool_name":"Agent","tool_response":{"type":"tool_result","content":"You have hit your session limit. Please try again after the reset."}}'
assert_rc "genuine unquoted sentinel exits 2 (arm fires)" 2 $?

echo "Test 22: snapshot path resolves via HANDOVER_DIR (not cwd), even from a different cwd"
S="$TMP/s22"; mkdir -p "$S"
FAKE_CWD="$TMP/fake-worktree-cwd"; mkdir -p "$FAKE_CWD"
mkdir -p "$FAKE_CWD/handovers"
H22="$TMP/handovers22"; mkdir -p "$H22"
(
    cd "$FAKE_CWD" || exit 1
    printf '%s\n' "$(cap_payload 'sid-022')" | \
        AUTO_ARM_STATE_DIR="$S" \
        AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
        HANDOVER_DIR="$H22" CLAUDE_PROJECT_DIR="" \
        bash "$HOOK" >/dev/null 2>"$STDERR_LOG"
)
assert_rc "worktree-cwd run exits 2 (arm fires)" 2 $?
snap_count_correct=$(count_glob "$H22" 'auto-arm-status-sub-*.md')
snap_count_wrong=$(count_glob "$FAKE_CWD/handovers" 'auto-arm-status-sub-*.md')
if [ "$snap_count_correct" = "1" ]; then
    echo "  PASS  snapshot written to HANDOVER_DIR (not cwd/handovers)"
    pass=$((pass+1))
else
    echo "  FAIL  snapshot written to HANDOVER_DIR (got $snap_count_correct in correct dir)"
    fail=$((fail+1))
fi
if [ "$snap_count_wrong" = "0" ]; then
    echo "  PASS  no snapshot in fake cwd/handovers"
    pass=$((pass+1))
else
    echo "  FAIL  no snapshot in fake cwd/handovers (got $snap_count_wrong — cwd-leak bug active)"
    fail=$((fail+1))
fi

echo "Test 23: Mode A snapshot resolves via hook_dir git root, not session cwd"
S="$TMP/s23"; mkdir -p "$S"
HOOK_REPO="$TMP/hook-repo"
mkdir -p "$HOOK_REPO/scripts/hooks" "$HOOK_REPO/scripts/lib" "$HOOK_REPO/handovers" "$TMP/conf23" "$TMP/cache23"
git init -q "$HOOK_REPO" 2>/dev/null || true
cp "$HOOK" "$HOOK_REPO/scripts/hooks/"
for lib in prim.sh canon-path.sh py-armor.sh load-dotenv.sh handover-path.sh; do
    cp "$(dirname "$HOOK")/../lib/$lib" "$HOOK_REPO/scripts/lib/"
done
FAKE_REPO="$TMP/fake-git-repo"; mkdir -p "$FAKE_REPO"
git init -q "$FAKE_REPO" 2>/dev/null || true
mkdir -p "$FAKE_REPO/handovers"
(
    cd "$FAKE_REPO" || exit 1
    printf '%s\n' "$(cap_payload 'sid-023')" | \
        AUTO_ARM_STATE_DIR="$S" \
        AUTO_ARM_BIN="$ARM_STUB" ARM_LOG_PATH="$ARM_LOG" \
        HANDOVER_DIR="" \
        HIMMEL_CONFIG_DIR="$TMP/conf23" HIMMELCTL_CACHE_DIR="$TMP/cache23" \
        CLAUDE_PROJECT_DIR="" \
        bash "$HOOK_REPO/scripts/hooks/auto-arm-on-subagent-cap.sh" >/dev/null 2>"$STDERR_LOG"
)
assert_rc "hook-repo run exits 2 (arm fires)" 2 $?
fake_snap_count=$(count_glob "$FAKE_REPO/handovers" 'auto-arm-status-sub-*.md')
if [ "$fake_snap_count" = "0" ]; then
    echo "  PASS  no snapshot leaked into fake cwd repo handovers (Mode A cwd-fix)"
    pass=$((pass+1))
else
    echo "  FAIL  snapshot leaked into fake cwd repo handovers — cwd bug still active (got $fake_snap_count)"
    fail=$((fail+1))
fi
hook_snap_count=$(count_glob "$HOOK_REPO/handovers" 'auto-arm-status-sub-sid-023*.md')
if [ "$hook_snap_count" = "1" ]; then
    echo "  PASS  snapshot landed in the hook repo handovers (Mode A path correct)"
    pass=$((pass+1))
else
    echo "  FAIL  snapshot not found in the hook repo handovers (got $hook_snap_count in $HOOK_REPO/handovers)"
    fail=$((fail+1))
fi

echo "Test 24: T3 Code thread -- nothing is scheduled, one line says T3 resumes it"
S="$TMP/s24"; mkdir -p "$S"
rm -f "$TMP/arm-calls.log"
CLAUDE_CODE_ENTRYPOINT=t3-code run_hook "$S" "$(cap_payload 'sid-024')"
assert_rc "T3 sentinel blocks once (exit 2)" 2 $?
assert_file "T3 sentinel starts no terminal Claude" absent "$TMP/arm-calls.log"
assert_grep "T3 sentinel says T3 resumes the thread" "Resume after usage limits" "$STDERR_LOG"
assert_grep "T3 sentinel says nothing resumes while the setting is off" "while it is off, nothing resumes this thread" "$STDERR_LOG"
rc=0; grep -q 'schedule_task' "$STDERR_LOG" || rc=$?
assert_rc "T3 sentinel asks for no scheduled task" 1 "$rc"
CLAUDE_CODE_ENTRYPOINT=t3-code run_hook "$S" "$(cap_payload 'sid-024')"
assert_rc "T3 second sentinel passes" 0 $?

echo "Test: no resume is scheduled -- the arm stub every run above was handed never ran"
assert_file "the hook runs no arm script" absent "$TMP/arm-calls.log"
echo
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
