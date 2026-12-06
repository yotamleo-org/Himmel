#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-merged-pr-commit.sh.
#
# Usage: bash scripts/hooks/test-block-merged-pr-commit.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOK_DIR/block-merged-pr-commit.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

FAILED=0
PASSED=0
SKIPPED=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_stderr_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "PASS $label (stderr contains '$needle')"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL $label — stderr did not contain '$needle'"
        echo "  Actual stderr: $haystack"
        FAILED=$((FAILED + 1))
    fi
}

SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT

STUB_DIR="$SANDBOX/stubs"
mkdir -p "$STUB_DIR"

GH_MERGED="$STUB_DIR/gh-merged"
cat > "$GH_MERGED" <<'EOF'
#!/usr/bin/env bash
echo "1"
EOF
chmod +x "$GH_MERGED"

GH_CLEAN="$STUB_DIR/gh-clean"
cat > "$GH_CLEAN" <<'EOF'
#!/usr/bin/env bash
echo "0"
EOF
chmod +x "$GH_CLEAN"

GH_ERROR="$STUB_DIR/gh-error"
cat > "$GH_ERROR" <<'EOF'
#!/usr/bin/env bash
echo "forge error" >&2
exit 1
EOF
chmod +x "$GH_ERROR"

GH_HANG="$STUB_DIR/gh-hang"
cat > "$GH_HANG" <<'EOF'
#!/usr/bin/env bash
sleep 30
echo "0"
EOF
chmod +x "$GH_HANG"

mkrepo() {
    local path="$1" branch="$2"
    mkdir -p "$path"
    git -C "$path" init -q
    git -C "$path" symbolic-ref HEAD "refs/heads/$branch"
    git -C "$path" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "init"
}

TESTREPO="$SANDBOX/testrepo"
mkrepo "$TESTREPO" "feat/my-feature"

MAINREPO="$SANDBOX/mainrepo"
mkrepo "$MAINREPO" "main"

run_hook() {
    local json="$1"; shift
    printf '%s' "$json" | env "$@" bash "$HOOK" 2>/dev/null
    echo "$?"
}

run_hook_stderr() {
    local json="$1"; shift
    local stderr_out
    stderr_out=$(printf '%s' "$json" | env "$@" bash "$HOOK" 2>&1 >/dev/null)
    local rc=$?
    printf '%s|%s' "$rc" "$stderr_out"
}

hook_json() {
    local cmd="$1" cwd="$2"
    local cmd_esc cwd_esc
    cmd_esc=$(printf '%s' "$cmd" | sed 's/\\/\\\\/g; s/"/\\"/g')
    cwd_esc=$(printf '%s' "$cwd" | sed 's/\\/\\\\/g; s/"/\\"/g')
    printf '{"tool_input":{"command":"%s"},"cwd":"%s"}' "$cmd_esc" "$cwd_esc"
}

echo "=== block-merged-pr-commit smoke tests ==="

assert_rc "T1 non-commit git-status" 0 "$(run_hook "$(hook_json 'git status' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")"

assert_rc "T2 commit-graph write" 0 "$(run_hook "$(hook_json 'git commit-graph write' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")"

assert_rc "T3 commit --dry-run" 0 "$(run_hook "$(hook_json 'git commit --dry-run -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")"

T4_RESULT=$(run_hook_stderr "$(hook_json 'git commit -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")
T4_RC="${T4_RESULT%%|*}"
T4_STDERR="${T4_RESULT#*|}"
assert_rc "T4 merged-branch commit blocks" 2 "$T4_RC"
assert_stderr_contains "T4 stderr names branch" "feat/my-feature" "$T4_STDERR"
assert_stderr_contains "T4 stderr mentions /worktree" "/worktree" "$T4_STDERR"

assert_rc "T5 clean-branch commit allows" 0 "$(run_hook "$(hook_json 'git commit -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_CLEAN")"

assert_rc "T6 bypass env var" 0 "$(run_hook "$(hook_json 'git commit -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED" MERGED_PR_COMMIT_OK=1)"

T7_RESULT=$(run_hook_stderr "$(hook_json 'git commit -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_ERROR")
T7_RC="${T7_RESULT%%|*}"
T7_STDERR="${T7_RESULT#*|}"
assert_rc "T7 forge-error fail-open" 0 "$T7_RC"
assert_stderr_contains "T7 forge-error warn" "forge unreachable" "$T7_STDERR"

T8_RESULT=$(run_hook_stderr "$(hook_json "git -C $TESTREPO commit -m x" "$MAINREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")
T8_RC="${T8_RESULT%%|*}"
T8_STDERR="${T8_RESULT#*|}"
assert_rc "T8 git -C dir resolves dir" 2 "$T8_RC"
assert_stderr_contains "T8 git -C stderr names branch" "feat/my-feature" "$T8_STDERR"

T9_RESULT=$(run_hook_stderr "$(hook_json 'git commit -m x' "$TESTREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")
T9_RC="${T9_RESULT%%|*}"
assert_rc "T9 cwd-only resolution" 2 "$T9_RC"

T10_REPO="$SANDBOX/t10-evil-repo"
mkrepo "$T10_REPO" "feat/evil-branch"
# shellcheck disable=SC2016  # literal $EVIL_REPO string in JSON is intentional
assert_rc "T10 dollar-VAR cd fails open (not false-block)" 0 \
    "$(run_hook "$(hook_json 'cd $EVIL_REPO && git commit -m x' "$MAINREPO")" \
        FORGE=github GH_CMD="$GH_MERGED" EVIL_REPO="$T10_REPO")"

if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
    T11_START=$(date +%s)
    T11_RC=$(run_hook "$(hook_json 'git commit -m x' "$TESTREPO")" \
        FORGE=github GH_CMD="$GH_HANG" BRANCH_SHIPPED_TIMEOUT=2)
    T11_END=$(date +%s)
    T11_ELAPSED=$((T11_END - T11_START))
    assert_rc "T11 hang guard exits 0" 0 "$T11_RC"
    if [ "$T11_ELAPSED" -lt 10 ]; then
        echo "PASS T11 hang bounded (${T11_ELAPSED}s < 10s)"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL T11 hang not bounded (${T11_ELAPSED}s >= 10s)"
        FAILED=$((FAILED + 1))
    fi
else
    echo "SKIP T11 hang-guard (no timeout/gtimeout available)"
    SKIPPED=$((SKIPPED + 1))
fi

T12_REPO="$SANDBOX/t12repo"
mkrepo "$T12_REPO" "feat/t12-branch"
T12_RESULT=$(run_hook_stderr "$(hook_json "cd $T12_REPO && git commit -m x" "$MAINREPO")" \
    FORGE=github GH_CMD="$GH_MERGED")
T12_RC="${T12_RESULT%%|*}"
T12_STDERR="${T12_RESULT#*|}"
assert_rc "T12 literal cd resolves dir" 2 "$T12_RC"
assert_stderr_contains "T12 literal cd stderr names branch" "feat/t12-branch" "$T12_STDERR"

T13_BASE="$SANDBOX/t13"
mkdir -p "$T13_BASE"
mkrepo "$T13_BASE/evilrepo" "feat/evil-merged"
# shellcheck disable=SC2016  # intentional literal glob in the command string
assert_rc "T13 glob in -C arg fails open (noglob fix)" 0 \
    "$(run_hook "$(hook_json 'git -C evilrep* commit -m x' "$T13_BASE")" \
        FORGE=github GH_CMD="$GH_MERGED")"

# shellcheck disable=SC2016  # intentional literal $VAR string
assert_rc "T14 dollar-VAR in -C arg fails open" 0 \
    "$(run_hook "$(hook_json 'git -C $VAR commit -m x' "$MAINREPO")" \
        FORGE=github GH_CMD="$GH_MERGED")"

echo ""
echo "Results: $PASSED passed, $FAILED failed, $SKIPPED skipped"
if [ "$FAILED" -gt 0 ]; then
    exit 1
fi
exit 0
