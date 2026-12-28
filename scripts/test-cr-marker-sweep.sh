#!/usr/bin/env bash
# Hermetic test for the cr-pending marker sweep in clean-garden.sh.
#
# Tests only the sweep classification rules, not the full prune-worktree flow.
# Uses a temp git repo with fake markers and a stub `gh` binary so no network
# calls are made. Follows the pattern of scripts/hooks/test-*.sh.
#
# Classification rules under test:
#   A. Branch still exists locally       → KEEP   (no gh call needed)
#   B. Branch gone, open PR exists (gh)  → KEEP   (noted, not deleted)
#   C. Branch gone, no open PR (gh)      → SWEEP
#   D. Branch gone, gh unavailable       → SWEEP  (local-only fallback)
#   F. Branch gone, gh present but FAILS → KEEP   (unknown PR state ≠ no PR)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLEAN_GARDEN="$SCRIPT_DIR/worktree.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2317,SC2329  # invoked by the EXIT trap
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

# shellcheck source=lib/prim.sh
. "$SCRIPT_DIR/lib/prim.sh" || exit 1
TMP_ROOT=$(tmpdir) || { echo "setup: cannot make the fixture root" >&2; exit 1; }
export HOME="$TMP_ROOT/home" TMPDIR="$TMP_ROOT/tmp" HIMMEL_WORKTREE_LOG_DIR="$TMP_ROOT/worktree-logs"
mkdir -p "$HOME" "$TMPDIR" || { echo "setup: cannot make the fixture home" >&2; exit 1; }
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
TMP_ROOT_UNIX="$TMP_ROOT"

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || {
    git init -q "$REPO"
    git -C "$REPO" symbolic-ref HEAD refs/heads/main || true
}
git -C "$REPO" -c user.email=t@test.com -c user.name=t commit -q --allow-empty -m "init"
git -C "$REPO" branch -m main 2>/dev/null || true
git -C "$REPO" remote add origin https://github.com/owner/repo.git

COMMON_DIR=$(git -C "$REPO" rev-parse --git-common-dir)
case "$COMMON_DIR" in /*|?:/*|?:\\*) ;; *) COMMON_DIR="$REPO/$COMMON_DIR" ;; esac
CR_DIR="${COMMON_DIR}/cr-pending"
mkdir -p "$CR_DIR"

write_marker() {
    local branch="$1"
    local marker="${CR_DIR}/${branch}"
    mkdir -p "$(dirname "$marker")"
    printf '2026-06-12T00:00:00+00:00 | deadbeef\n' > "$marker"
}

make_stub_gh() {
    local stub_dir="$TMP_ROOT_UNIX/bin"
    mkdir -p "$stub_dir"
    local branch="${1:-__none__}"
    local count="${2:-0}"
    cat > "$stub_dir/gh" <<STUB
#!/usr/bin/env bash
# Stub gh for the forge github backend. Open-PR query (forge_pr_find_open) uses
# \`--jq '.[0].number // ""'\`, so it emits a PR NUMBER when an open PR exists
# for branch '$branch' (count $count) or empty otherwise. Merged query
# (forge_pr_has_merged) uses \`--jq length\`, so it emits a count.
args="\$*"
if echo "\$args" | grep -q "auth status"; then
    exit 0
fi
if echo "\$args" | grep -q "repo view"; then
    echo "owner/repo"
    exit 0
fi
if echo "\$args" | grep -q -- "--state open"; then
    # forge_pr_find_open → PR number (open exists) or empty (none).
    if echo "\$args" | grep -q -- "--head $branch" && [ "$count" -gt 0 ]; then
        echo "42"
    fi
    exit 0
fi
if echo "\$args" | grep -q -- "--state merged"; then
    # forge_pr_has_merged → count.
    echo "0"
    exit 0
fi
exit 0
STUB
    chmod +x "$stub_dir/gh"
    echo "$stub_dir"
}

run_sweep_only() {
    local stub_bin_dir="$1"
    (
        # shellcheck disable=SC2030  # PATH override scoped to this subshell on purpose
        export PATH="${stub_bin_dir}:${PATH}"
        cd "$REPO" || exit 1
        bash "$CLEAN_GARDEN" prune 2>&1
    )
}

echo "TEST A: branch exists locally -> marker kept"
git -C "$REPO" checkout -q -b feat/alive
git -C "$REPO" checkout -q main
write_marker "feat/alive"

STUB_BIN=$(make_stub_gh "__none__" 0)
out=$(run_sweep_only "$STUB_BIN")

if [ -f "${CR_DIR}/feat/alive" ]; then
    pass "A: marker kept (branch exists locally)"
else
    fail "A: marker was swept but branch still exists" "out: $out"
fi
case "$out" in
    *"kept (branch exists)"*) pass "A: sweep summary mentions kept-branch count" ;;
    *) fail "A: expected 'kept (branch exists)' in output" "out: $out" ;;
esac

echo "TEST B: branch gone locally, open PR -> marker kept"
write_marker "feat/open-pr"

STUB_BIN=$(make_stub_gh "feat/open-pr" 1)
out=$(run_sweep_only "$STUB_BIN")

if [ -f "${CR_DIR}/feat/open-pr" ]; then
    pass "B: marker kept (open PR)"
else
    fail "B: marker was swept despite open PR" "out: $out"
fi
case "$out" in
    *"open PR"*) pass "B: sweep noted open-PR branch" ;;
    *) fail "B: expected 'open PR' note in output" "out: $out" ;;
esac

echo "TEST C: branch gone, no open PR -> marker swept"
write_marker "fix/stale-merged"

STUB_BIN=$(make_stub_gh "__none__" 0)
out=$(run_sweep_only "$STUB_BIN")

if [ -f "${CR_DIR}/fix/stale-merged" ]; then
    fail "C: stale marker not swept" "out: $out"
else
    pass "C: stale marker swept (no open PR)"
fi
case "$out" in
    *"swept"*) pass "C: sweep summary mentions swept count" ;;
    *) fail "C: expected 'swept' in output" "out: $out" ;;
esac

echo "TEST D: gh unavailable, branch gone -> marker swept (local-only fallback)"
write_marker "chore/no-gh-branch"
NOAUTH_BIN="$TMP_ROOT_UNIX/noauthbin"
mkdir -p "$NOAUTH_BIN"
printf '#!/usr/bin/env bash\nexit 1\n' > "$NOAUTH_BIN/gh"
chmod +x "$NOAUTH_BIN/gh"

out=$(run_sweep_only "$NOAUTH_BIN")

if [ -f "${CR_DIR}/chore/no-gh-branch" ]; then
    fail "D: marker not swept when gh unavailable and branch gone" "out: $out"
else
    pass "D: marker swept (gh unavailable, branch gone)"
fi

echo "TEST E: --dry-run does not delete markers"
write_marker "fix/dry-run-test"

STUB_BIN=$(make_stub_gh "__none__" 0)
dry_out=$(
    # shellcheck disable=SC2031  # subshell-scoped PATH override, intentional
    export PATH="${STUB_BIN}:${PATH}"
    cd "$REPO" || exit 1
    bash "$CLEAN_GARDEN" prune --dry-run 2>&1
)

if [ -f "${CR_DIR}/fix/dry-run-test" ]; then
    pass "E: dry-run preserved marker"
else
    fail "E: dry-run deleted marker (must not mutate)" "out: $dry_out"
fi
case "$dry_out" in
    *"DRY"*"sweep"*|*"would sweep"*) pass "E: dry-run announced sweep intent" ;;
    *) fail "E: expected dry-run sweep message" "out: $dry_out" ;;
esac

echo "TEST F: gh query fails -> marker kept (PR state unknown)"
write_marker "fix/gh-flaky"
FLAKY_BIN="$TMP_ROOT_UNIX/flakybin"
mkdir -p "$FLAKY_BIN"
cat > "$FLAKY_BIN/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "pr list" <<<"$args"; then
    if grep -q -- <<<"$args" "--state merged"; then echo "[]"; exit 0; fi
    echo "gh: connection timed out" >&2
    exit 1
fi
exit 0
STUB
chmod +x "$FLAKY_BIN/gh"

out=$(run_sweep_only "$FLAKY_BIN")

if [ -f "${CR_DIR}/fix/gh-flaky" ]; then
    pass "F: marker kept when gh query fails"
else
    fail "F: marker swept on gh failure (unknown PR state must keep)" "out: $out"
fi
case "$out" in
    *"PR state unknown"*) pass "F: warn message names unknown PR state" ;;
    *) fail "F: expected 'PR state unknown' warning" "out: $out" ;;
esac

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
