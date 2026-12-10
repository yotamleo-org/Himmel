#!/usr/bin/env bash
# Promise: a suite fixture that is not one absolute line under its own temp root, or whose git common dir is outside it, never reaches worktree.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/testlib-fixture-root-guard.sh"

PASS=0
FAIL=0
export FRG_CHECK_HOME=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }

# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/himmel-tmp.sh" || exit 1
ROOT=$(himmel_tmp_mkdir frg) || exit 1
OUTSIDE=$(himmel_tmp_mkdir frg-out) || exit 1
ROOT=$(realpath "$ROOT") || exit 1
OUTSIDE=$(realpath "$OUTSIDE") || exit 1
trap 'rm -rf "$ROOT" "$OUTSIDE"' EXIT
cd "$ROOT" || exit 1

STUB="$ROOT/worktree-stub.sh"
CALLS="$ROOT/stub-calls"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$PWD" "$*" >> "%s"\n' "$CALLS" > "$STUB"
chmod +x "$STUB"
: > "$CALLS"

guarded_prune() {
    local repo="$1"
    frg_check "$ROOT" "$repo" || return 1
    ( cd "$repo" && bash "$STUB" prune )
}
calls() { grep -c . "$CALLS" || true; }
expect_calls() { if [ "$(calls)" = "$1" ]; then pass "$2"; else fail "$2" "calls=$(calls)"; fi; }

echo "ROW: the old make_repo shape returned git's stdout as the path (the incident)"
old_make_repo() {
    local repo="$ROOT/$1"
    git init -q "$repo"
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name t
    git -C "$repo" commit -q --allow-empty -m base
    git -C "$repo" commit -m again
    printf '%s\n' "$repo"
}
old_make_repo repo-old >/dev/null 2>&1
old_out=$(old_make_repo repo-old 2>/dev/null)
if [ "$(printf '%s\n' "$old_out" | grep -c .)" -gt 1 ]; then pass "reused name: old shape yields a multi-line path"; else fail "reused name: old shape yields a multi-line path" "$old_out"; fi
if guarded_prune "$old_out" 2>/dev/null; then fail "multi-line path reaches prune"; else pass "multi-line path is refused before prune"; fi
expect_calls 0 "stub worktree.sh never invoked (multi-line)"

echo "ROW: a reused fixture name is refused"
if frg_make_repo "$ROOT" repo-a >/dev/null 2>&1; then pass "first make_repo succeeds"; else fail "first make_repo succeeds"; fi
if frg_make_repo "$ROOT" repo-a >/dev/null 2>&1; then fail "reused name refused"; else pass "reused name refused"; fi

echo "ROW: a failed git init is refused"
SHIM="$ROOT/shim"; mkdir -p "$SHIM"
printf '#!/bin/sh\ncase "$*" in *init*) exit 1;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SHIM/git"
chmod +x "$SHIM/git"
if PATH="$SHIM:$PATH" frg_make_repo "$ROOT" repo-fail >/dev/null 2>&1; then fail "failed git init refused"; else pass "failed git init refused"; fi

echo "ROW: a git common dir outside the root is refused"
if ! { git init -q "$OUTSIDE/real" && git -C "$OUTSIDE/real" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base \
    && git -C "$OUTSIDE/real" worktree add -q "$ROOT/linked" -b linked; }; then echo "setup: outside repo fixture failed" >&2; exit 1; fi
if guarded_prune "$ROOT/linked" 2>/dev/null; then fail "outside common dir refused"; else pass "outside common dir refused"; fi
expect_calls 0 "stub worktree.sh never invoked (outside common dir)"

echo "ROW: an empty path (make_repo aborted before its printf) is refused and the stub never runs"
EMPTY=""
if guarded_prune "$EMPTY" 2>/dev/null; then fail "empty path refused"; else pass "empty path refused"; fi
expect_calls 0 "stub worktree.sh never invoked (empty path)"

echo "ROW: relative, empty and outside-root paths are refused"
for bad in "" "repo-a" "$OUTSIDE/real"; do
    if frg_check "$ROOT" "$bad" 2>/dev/null; then fail "refused: [$bad]"; else pass "refused: [$bad]"; fi
done

echo "ROW: HOME outside the root is refused when the suite exports HOME"
if FRG_CHECK_HOME=1 HOME="$OUTSIDE" frg_check "$ROOT" "$ROOT/repo-a" 2>/dev/null; then fail "HOME outside refused"; else pass "HOME outside refused"; fi
mkdir -p "$ROOT/home"
if FRG_CHECK_HOME=1 HOME="$ROOT/home" frg_check "$ROOT" "$ROOT/repo-a" 2>/dev/null; then pass "HOME inside accepted"; else fail "HOME inside accepted"; fi

echo "ROW: the happy path passes and reaches the stub once"
if guarded_prune "$ROOT/repo-a"; then pass "happy path"; else fail "happy path"; fi
expect_calls 1 "stub invoked exactly once"

echo "ROW: no worktree.sh call in the guarded suites bypasses the guard"
for s in test-clean-stray-sweep test-worktree-orphans test-clean-only test-clean-fresh-lock \
         test-clean-garden-accounting test-new-worktree-ceiling handover/chief-kit/test-close-sweep; do
    f="$SCRIPT_DIR/$s.sh"
    if ! grep -q 'testlib-fixture-root-guard.sh' "$f"; then fail "$s sources the guard"; continue; fi
    bad=$(awk '/frg_check/ { seen = NR } /bash "\$(CLEAN_GARDEN|WORKTREE_SH|NEW_WT)"/ { if (!seen) print FILENAME ":" NR } { if (seen && NR - seen > 12) seen = 0 }' "$f")
    if [ -z "$bad" ]; then pass "$s: every worktree.sh call follows frg_check"; else fail "$s: unguarded call" "$bad"; fi
done

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
