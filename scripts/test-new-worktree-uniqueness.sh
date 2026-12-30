#!/usr/bin/env bash
# test-new-worktree-uniqueness.sh — tests for the merged-PR uniqueness guard
# in _new-worktree.sh.
#
# Self-contained: builds a throwaway temp git repo, stubs GH_CMD, and runs
# _new-worktree.sh with --no-install. No live remote or gh binary required.
#
# Bash 3.2-safe; shellcheck-clean.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEW_WT="$SCRIPT_DIR/_new-worktree.sh"

PASS=0
FAIL=0
SKIP=0

_pass() { printf 'PASS  %s\n' "$1"; PASS=$(( PASS + 1 )); }
_fail() { printf 'FAIL  %s\n  -> %s\n' "$1" "$2"; FAIL=$(( FAIL + 1 )); }
_skip() { printf 'SKIP  %s\n  -> %s\n' "$1" "$2"; SKIP=$(( SKIP + 1 )); }

_has_timeout() {
    command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1
}

TMPBASE="${TMPDIR:-/tmp}/test-nwu-$$"
mkdir -p "$TMPBASE"
# shellcheck disable=SC2064
trap 'rm -rf "$TMPBASE"' EXIT

REPO="$TMPBASE/repo"
git init -q "$REPO"
git -C "$REPO" config user.email "test@test.local"
git -C "$REPO" config user.name "Test"
git -C "$REPO" commit -q --allow-empty -m "init"
git -C "$REPO" remote add origin "$TMPBASE/no-such-origin.git"

_make_stub() {
    local name="$1"
    local script="$2"
    local dir="$TMPBASE/stubs/$name"
    mkdir -p "$dir"
    local f="$dir/gh"
    printf '#!/usr/bin/env bash\n%s\n' "$script" > "$f"
    chmod +x "$f"
    printf '%s' "$f"
}

GH_MERGED="$(_make_stub merged 'echo "1"')"

GH_NOT_MERGED="$(_make_stub not-merged 'echo "0"')"

GH_ERROR="$(_make_stub error 'echo "forge-err" >&2; exit 1')"

_run() {
    local branch="$1"; shift
    local env_pairs=""
    for pair in "$@"; do
        env_pairs="$env_pairs $pair"
    done

    local out_f="$TMPBASE/run-out.txt"
    local err_f="$TMPBASE/run-err.txt"
    local rc=0
    # shellcheck disable=SC2086
    ( cd "$REPO" && env FORGE=github $env_pairs bash "$NEW_WT" "$branch" --no-install ) \
        >"$out_f" 2>"$err_f" || rc=$?
    _LAST_STDOUT=$(cat "$out_f")
    _LAST_STDERR=$(cat "$err_f")
    _LAST_RC=$rc
}
_LAST_STDOUT=""
_LAST_STDERR=""
_LAST_RC=0

BRANCH_MERGED="feat/test-merged-pr"
BRANCH_CLEAN="feat/test-clean-pr"

NAME="Case 1: merged branch → exit 1 + maps-to-a-merged-PR error"
if ! _has_timeout; then
    _skip "$NAME" "neither 'timeout' nor 'gtimeout' found — cannot exercise timeout wrapper"
else
    git -C "$REPO" remote remove origin
    _run "$BRANCH_MERGED" "GH_CMD=$GH_MERGED"
    git -C "$REPO" remote add origin "$TMPBASE/no-such-origin.git"
    if [ "$_LAST_RC" -eq 1 ] && grepq "$_LAST_STDERR" "maps to a merged PR" && [ ! -e "$REPO/.claude/worktrees/${BRANCH_MERGED//\//+}" ]; then
        _pass "$NAME"
    else
        _fail "$NAME" "rc=$_LAST_RC stderr=[$_LAST_STDERR]"
    fi
fi

NAME="Case 2: REUSE_MERGED_BRANCH_OK=1 + merged stub → passes uniqueness check"
if ! _has_timeout; then
    _skip "$NAME" "neither 'timeout' nor 'gtimeout' found — cannot exercise timeout wrapper"
else
    _run "$BRANCH_MERGED" "GH_CMD=$GH_MERGED" "REUSE_MERGED_BRANCH_OK=1"
    no_uniqueness_err=0
    reaches_fetch=0
    if ! grepq "$_LAST_STDERR" "maps to a merged PR"; then
        no_uniqueness_err=1
    fi
    combined="$_LAST_STDOUT $_LAST_STDERR"
    if grepq "$combined" -i "fetch\|remote\|network\|connect\|not found"; then
        reaches_fetch=1
    fi
    if [ "$no_uniqueness_err" -eq 1 ] && grepq "$_LAST_STDERR" "git fetch"; then
        _pass "$NAME"
    else
        _fail "$NAME" "rc=$_LAST_RC stderr=[$_LAST_STDERR] reaches_fetch=$reaches_fetch"
    fi
fi

NAME="Case 3: not-merged stub → proceeds past uniqueness check (reaches fetch)"
if ! _has_timeout; then
    _skip "$NAME" "neither 'timeout' nor 'gtimeout' found — cannot exercise timeout wrapper"
else
    _run "$BRANCH_CLEAN" "GH_CMD=$GH_NOT_MERGED"
    no_uniqueness_err=0
    if ! grepq "$_LAST_STDERR" "maps to a merged PR"; then
        no_uniqueness_err=1
    fi
    combined="$_LAST_STDOUT $_LAST_STDERR"
    reaches_fetch=0
    if grepq "$combined" -i "fetch\|remote\|network\|connect\|not found"; then
        reaches_fetch=1
    fi
    if [ "$no_uniqueness_err" -eq 1 ] && grepq "$_LAST_STDERR" "git fetch"; then
        _pass "$NAME"
    else
        _fail "$NAME" "rc=$_LAST_RC stderr=[$_LAST_STDERR]"
    fi
fi

NAME="Case 4: forge-error stub → WARN uniqueness skipped + proceeds"
if ! _has_timeout; then
    _skip "$NAME" "neither 'timeout' nor 'gtimeout' found — cannot exercise timeout wrapper"
else
    _run "$BRANCH_CLEAN" "GH_CMD=$GH_ERROR"
    has_warn=0
    no_uniqueness_err=0
    if grepq "$_LAST_STDERR" "uniqueness-vs-merged-PR check skipped"; then
        has_warn=1
    fi
    if ! grepq "$_LAST_STDERR" "maps to a merged PR"; then
        no_uniqueness_err=1
    fi
    if [ "$has_warn" -eq 1 ] && [ "$no_uniqueness_err" -eq 1 ] && grepq "$_LAST_STDERR" "git fetch"; then
        _pass "$NAME"
    else
        _fail "$NAME" "rc=$_LAST_RC has_warn=$has_warn no_uniqueness_err=$no_uniqueness_err stderr=[$_LAST_STDERR]"
    fi
fi

echo ""
printf 'Results: %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
