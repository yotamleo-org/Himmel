#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-no-force-push.sh.
#
# Covers:
#   1. New remote branch (remote_sha all-zero) -> exit 0 (not a force).
#   2. Branch deletion (local_sha all-zero) -> exit 0.
#   3. Fast-forward push -> exit 0.
#   4. Force-push to non-main -> warn + exit 0.
#   5. Force-push to main -> exit 1 + helpful stderr.
#   6. SKIP_FORCE_PUSH_GATE=1 silences non-main warnings but does NOT
#      bypass main refuse.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/check-no-force-push.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

PASS=0; FAIL=0; TMP_ROOT=""
# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_rc() {
    local n="$1" want="$2" got="$3"
    if [ "$want" = "$got" ]; then pass "$n"; else fail "$n" "want=$want got=$got"; fi
}
assert_eq_text() {
    local n="$1" want="$2" got="$3"
    if [ "$want" = "$got" ]; then pass "$n"; else fail "$n" "want='$want' got='$got'"; fi
}
assert_contains() {
    local n="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$n"; else fail "$n" "missing: $needle"; fi
}

TMP_ROOT=$(fixture_mktemp_dir) || exit 1
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi

REPO="$TMP_ROOT/repo"
mkdir -p "$REPO" || exit 1
(
    fixture_enter_git_init_dir "$REPO" || exit 1
    git init -q --initial-branch=main 2>/dev/null || git init -q
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "c1"
    git branch -m main 2>/dev/null || true
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "c2"
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "c3"
    git checkout -q -b feat/x
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "c4-divergent"
) || exit 1
SHA_C2=$(git -C "$REPO" rev-parse main~1)
SHA_C3=$(git -C "$REPO" rev-parse main)
SHA_C4=$(git -C "$REPO" rev-parse feat/x)
Z=0000000000000000000000000000000000000000

run() {
    (
        # shellcheck disable=SC2164
        cd "$REPO" || exit 99
        printf '%s\n' "$1" | bash "$HOOK" 2>&1
    )
}

echo "TEST: new remote branch -> exit 0"
rc=0
out=$(run "refs/heads/feat/x $SHA_C4 refs/heads/feat/x $Z") || rc=$?
assert_rc "new-branch rc=0" "0" "$rc"

echo "TEST: branch deletion -> exit 0"
rc=0
out=$(run "(delete) $Z refs/heads/feat/x $SHA_C4") || rc=$?
assert_rc "delete rc=0" "0" "$rc"

echo "TEST: fast-forward push -> exit 0"
rc=0
out=$(run "refs/heads/main $SHA_C3 refs/heads/main $SHA_C2") || rc=$?
assert_rc "ff-push rc=0" "0" "$rc"

echo "TEST: force-push to non-main -> warn + exit 0"
rc=0
out=$(run "refs/heads/feat/x $SHA_C4 refs/heads/feat/x $SHA_C3") || rc=$?
git -C "$REPO" checkout -q -b feat/y "$SHA_C2"
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "c-divergent-from-c2"
SHA_DIVERGENT=$(git -C "$REPO" rev-parse feat/y)
rc=0
out=$(run "refs/heads/feat/y $SHA_DIVERGENT refs/heads/feat/y $SHA_C3") || rc=$?
assert_rc "non-main force rc=0" "0" "$rc"
assert_contains "warns about force" "force-push detected" "$out"

echo "TEST: force-push to main -> exit 1"
rc=0
out=$(run "refs/heads/main $SHA_DIVERGENT refs/heads/main $SHA_C3") || rc=$?
assert_rc "force-main rc=1" "1" "$rc"
assert_contains "stderr explains force-main" "Force-push to 'main' is not allowed" "$out"

echo "TEST: SKIP_FORCE_PUSH_GATE=1 silences non-main"
rc=0
out=$(SKIP_FORCE_PUSH_GATE=1 run "refs/heads/feat/y $SHA_DIVERGENT refs/heads/feat/y $SHA_C3") || rc=$?
assert_rc "skip non-main rc=0" "0" "$rc"

echo "TEST: SKIP_FORCE_PUSH_GATE=1 does NOT bypass main"
rc=0
out=$(SKIP_FORCE_PUSH_GATE=1 run "refs/heads/main $SHA_DIVERGENT refs/heads/main $SHA_C3") || rc=$?
assert_rc "skip-main still refused rc=1" "1" "$rc"

run_env() {
    (
        cd "$REPO" || exit 99
        env -u PRE_COMMIT -u PRE_COMMIT_FROM_REF -u PRE_COMMIT_TO_REF -u PRE_COMMIT_REMOTE_BRANCH \
            -u PRE_COMMIT_LOCAL_BRANCH -u PRE_COMMIT_REMOTE_NAME -u PRE_COMMIT_REMOTE_URL "$@" bash "$HOOK" </dev/null 2>&1
    )
}
NO_REMOTE="$TMP_ROOT/no-such-remote.git"

echo "TEST: pre-commit shape (empty stdin + PRE_COMMIT_*), forced update of main -> exit 1"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C3" PRE_COMMIT_TO_REF="$SHA_DIVERGENT" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$NO_REMOTE") || rc=$?
assert_rc "env force-main rc=1" "1" "$rc"
assert_contains "env stderr explains force-main" "Force-push to 'main' is not allowed" "$out"

BARE_FF="$TMP_ROOT/remote-ff.git"
git init -q --bare --initial-branch=main "$BARE_FF"
git -C "$REPO" push -q "$BARE_FF" "$SHA_C2:refs/heads/main"

echo "TEST: pre-commit shape, fast-forward of main over the remote's tip -> exit 0"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BARE_FF") || rc=$?
assert_rc "env ff-main rc=0" "0" "$rc"
assert_eq_text "env ff-main prints no diagnostics" "" "$out"

echo "TEST: pre-commit shape, remote tip of main unreadable -> fail CLOSED"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$NO_REMOTE") || rc=$?
assert_rc "env unreadable-remote main rc=1" "1" "$rc"
assert_contains "env unreadable-remote says why" "could not read the remote tip" "$out"

echo "TEST: pre-commit shape, forced update of main against the remote's tip -> one diagnostic, exit 1"
rc=0
BARE_C3="$TMP_ROOT/remote-c3.git"
git init -q --bare --initial-branch=main "$BARE_C3"
git -C "$REPO" push -q "$BARE_C3" "$SHA_C3:refs/heads/main"
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C3" PRE_COMMIT_TO_REF="$SHA_DIVERGENT" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BARE_C3") || rc=$?
assert_rc "env force-main over real tip rc=1" "1" "$rc"
assert_eq_text "env force-main diagnostic printed once" "1" "$(grep -c -F "Force-push to 'main' is not allowed" <<< "$out")"

echo "TEST: pre-commit shape, fast-forward of a feature branch -> exit 0"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/feat/x PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$NO_REMOTE") || rc=$?
assert_rc "env ff-feature rc=0" "0" "$rc"

echo "TEST: pre-commit shape, force-push to non-main -> warn + exit 0"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C3" PRE_COMMIT_TO_REF="$SHA_DIVERGENT" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/feat/y PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$NO_REMOTE") || rc=$?
assert_rc "env force-other rc=0" "0" "$rc"
assert_contains "env warns about force" "force-push detected" "$out"

echo "TEST: PRE_COMMIT=1 but no pushed ref -> fail CLOSED"
rc=0
out=$(run_env PRE_COMMIT=1) || rc=$?
assert_rc "env no-ref rc=1" "1" "$rc"
assert_contains "env no-ref says refusing" "refusing" "$out"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH=refs/heads/main) || rc=$?
assert_rc "env no-local-sha rc=1" "1" "$rc"

echo "TEST: empty stdin, no pre-commit env (no-op push) -> exit 0"
rc=0
out=$(run_env) || rc=$?
assert_rc "no-env no-op rc=0" "0" "$rc"

echo "TEST: pre-commit's from-ref is a stand-in (remote tip unknown locally) -> remote consulted, exit 1"
BARE="$TMP_ROOT/remote.git"
git init -q --bare --initial-branch=main "$BARE"
git -C "$REPO" push -q "$BARE" "$SHA_C3:refs/heads/main"
OTHER="$TMP_ROOT/other"
git clone -q "$BARE" "$OTHER"
SHA_REMOTE_ONLY=$(git -C "$OTHER" -c user.email=t@test.com -c user.name=test commit-tree "main^{tree}" -p "$SHA_C3" -m "someone else")
git -C "$OTHER" push -q origin "$SHA_REMOTE_ONLY:refs/heads/main"
SHA_LOCAL_ONLY=$(git -C "$REPO" -c user.email=t@test.com -c user.name=test commit-tree "$SHA_C3^{tree}" -p "$SHA_C3" -m "local only")
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C3" PRE_COMMIT_TO_REF="$SHA_LOCAL_ONLY" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BARE") || rc=$?
assert_rc "stand-in from-ref rc=1" "1" "$rc"

echo "TEST: whole-tree push (no from/to ref) over a diverged remote main -> exit 1; new remote branch -> exit 0"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_LOCAL_BRANCH="$SHA_LOCAL_ONLY" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BARE") || rc=$?
assert_rc "whole-tree over diverged main rc=1" "1" "$rc"
rc=0
out=$(run_env PRE_COMMIT=1 PRE_COMMIT_LOCAL_BRANCH="$SHA_LOCAL_ONLY" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/feat/new PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BARE") || rc=$?
assert_rc "whole-tree new branch rc=0" "0" "$rc"

echo "TEST: relative call with CDPATH exported, force-push to main -> exit 1"
mkdir -p "$REPO/rel/hooks" "$REPO/rel/guardrails"
cp "$HOOK" "$REPO/rel/hooks/"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$REPO/rel/guardrails/"
rc=0
out=$(cd "$REPO" && printf '%s\n' "refs/heads/main $SHA_DIVERGENT refs/heads/main $SHA_C3" \
    | CDPATH=. bash rel/hooks/check-no-force-push.sh 2>&1) || rc=$?
assert_rc "relative call, CDPATH exported, force-main rc=1" "1" "$rc"
assert_contains "relative call, CDPATH exported, explains force-main" "Force-push to 'main' is not allowed" "$out"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
