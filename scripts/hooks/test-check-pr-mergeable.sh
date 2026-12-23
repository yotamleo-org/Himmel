#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-pr-mergeable.sh.
#
# Covers:
#   1. main branch -> exit 0 (no gate).
#   2. gh missing -> exit 0 (best-effort).
#   3. No PR -> exit 0.
#   4. PR MERGEABLE -> exit 0.
#   5. PR CONFLICTING -> exit 1 + helpful stderr.
#   6. SKIP_PR_MERGEABLE=1 short-circuits even on CONFLICTING.
#   7. Stdin drained (pipe with multi-line input does not deadlock).
#   8. CONFLICTING but provably STALE (base merged into local head, clean tree)
#      -> exit 0 (carve-out).
#   9. CONFLICTING + base NOT an ancestor of local head -> exit 1, message
#      names the sanctioned recovery.
#  10. CONFLICTING + base IS an ancestor BUT pushed tree carries conflict
#      markers -> exit 1 (the marker guard catches a botched resolution).
#  11. CONFLICTING + base IS an ancestor, tree has NO markers, but the
#      conflict-marker `git diff` itself FAILS -> exit 1 (a failed diff is
#      inconclusive evidence, not a clean tree — must not silently allow).
#  13-14. Warn-only re-push check: recent CI start + unfinished
#      checks warns (rc=0); finished checks, or an old start, stay silent.
#  12. CONFLICTING + base WOULD be an ancestor but refreshing `origin/<base>`
#      (the pre-ancestor-check `git fetch`) FAILS -> exit 1 (a stale cached
#      remote-tracking ref is inconclusive evidence, not proof of staleness).
set -uo pipefail
unset PRE_COMMIT_TO_REF FAKE_GIT_MERGE_TREE_RC FAKE_GIT_FETCH_MOVES_TO

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/check-pr-mergeable.sh"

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
assert_contains() {
    local n="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$n"; else fail "$n" "missing: $needle"; fi
}
assert_rc() {
    local n="$1" want="$2" got="$3"
    if [ "$want" = "$got" ]; then pass "$n"; else fail "$n" "want=$want got=$got"; fi
}

TMP_ROOT=$(mktemp -d); if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi

FAKE_GH="$TMP_ROOT/gh-fake.sh"
cat >"$FAKE_GH" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
    "auth status")
        [ "${FAKE_GH_AUTH:-ok}" = "ok" ] && exit 0 || exit 1
        ;;
    "pr view")
        if [ "${FAKE_GH_NO_PR:-0}" = "1" ]; then
            # gh pr view exits non-zero with no stdout when no PR exists; the
            # forge backend's `|| return 0` turns that into an empty verdict.
            exit 1
        fi
        # Emit per the --json fields the caller asked for:
        #  - forge_pr_mergeable: `gh pr view <branch> --json
        #    baseRefName,headRefOid --jq ...` -> "<base> <headoid>".
        #  - check-pr-mergeable's staleness carve-out:
        #    `gh pr view <branch> --json baseRefName --jq ...` -> "<base>".
        for _f in "$@"; do
            case "$_f" in
                statusCheckRollup)
                    printf '%s\n' "${FAKE_GH_ROLLUP:-0|}"
                    exit 0
                    ;;
                baseRefName,headRefOid)
                    printf '%s %s\n' "${FAKE_GH_BASE:-main}" "${FAKE_GH_HEAD:?FAKE_GH_HEAD unset}"
                    exit 0
                    ;;
            esac
        done
        printf '%s\n' "${FAKE_GH_BASE:-main}"
        exit 0
        ;;
esac
exit 0
FAKE
chmod +x "$FAKE_GH"

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || git init -q "$REPO"
(
    cd "$REPO" || exit 99
    git config user.email t@test.com; git config user.name test
    printf 'a\nb\nc\n' > f; git add f; git commit -q -m "init"
    git branch -m main 2>/dev/null || true
    git checkout -q -b feat/clean
    echo x > g; git add g; git commit -q -m clean
    git checkout -q -b feat/conflict main
    printf 'a\nTHEIRS\nc\n' > f; git add f; git commit -q -m theirs
    git checkout -q main
    printf 'a\nOURS\nc\n' > f; git add f; git commit -q -m ours
    git checkout -q -b feat/test main
    git remote add origin https://github.com/test/test.git
)
CLEAN_OID=$(git -C "$REPO" rev-parse feat/clean)
CONFLICT_OID=$(git -C "$REPO" rev-parse feat/conflict)

REAL_GIT=$(command -v git)
FAKE_GIT_BIN="$TMP_ROOT/fakegit"
mkdir -p "$FAKE_GIT_BIN"
cat >"$FAKE_GIT_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "fetch" ]; then
    [ "\${FAKE_GIT_FETCH_FAIL:-0}" = "1" ] && exit 1
    [ -z "\${FAKE_GIT_FETCH_MOVES_TO:-}" ] || [[ "\$*" != *:refs/remotes/origin/main ]] \
        || exec "$REAL_GIT" update-ref refs/remotes/origin/main "\$FAKE_GIT_FETCH_MOVES_TO"
    exit 0
fi
if [ "\$1" = "merge-tree" ] && [[ "\$3" == origin/* ]] && [ -n "\${FAKE_GIT_MERGE_TREE_RC:-}" ]; then
    exit "\$FAKE_GIT_MERGE_TREE_RC"
fi
if [ "\$1" = "diff" ] && [[ "\$2" == *...* ]] && [ "\${FAKE_GIT_DIFF_FAIL:-0}" = "1" ]; then
    exit 1
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAKE_GIT_BIN/git"
FAKE_GIT_BIN_POSIX="$FAKE_GIT_BIN"
if command -v cygpath >/dev/null 2>&1; then FAKE_GIT_BIN_POSIX=$(cygpath -u "$FAKE_GIT_BIN"); fi

# shellcheck disable=SC2120
run() {
    (
        # shellcheck disable=SC2030,SC2031,SC2164
        cd "$REPO" || exit 99
        # shellcheck disable=SC2030,SC2031
        export GH_CMD="$FAKE_GH"
        # shellcheck disable=SC2030,SC2031
        export PATH="$FAKE_GIT_BIN_POSIX:$PATH"
        printf 'refs/heads/feat/test sha refs/heads/feat/test sha\n' | bash "$HOOK" "$@"
    )
}

echo "TEST: main branch exits 0"
( cd "$REPO" || exit 99; git checkout -q main )
rc=0
out=$( cd "$REPO" || exit 99; printf '' | bash "$HOOK" 2>&1 ) || rc=$?
assert_rc "main rc=0" "0" "$rc"
( cd "$REPO" || exit 99; git checkout -q feat/test )

echo "TEST: master branch exits 0 (master is a protected default too)"
( cd "$REPO" || exit 99; git checkout -q -b master )
rc=0
out=$( cd "$REPO" || exit 99; printf '' | bash "$HOOK" 2>&1 ) || rc=$?
assert_rc "master rc=0" "0" "$rc"
( cd "$REPO" || exit 99; git checkout -q feat/test; git branch -D master 2>/dev/null || true )

echo "TEST: gh missing -> best-effort exit 0"
rc=0
out=$(
    cd "$REPO" || exit 99
    GH_CMD="/no/such/gh-binary" bash "$HOOK" </dev/null 2>&1
) || rc=$?
assert_rc "gh-missing rc=0" "0" "$rc"
assert_contains "stderr explains best-effort" "best-effort" "$out"

echo "TEST: no PR found -> exit 0"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_NO_PR=1; run 2>&1) || rc=$?
assert_rc "no-pr rc=0" "0" "$rc"

echo "TEST: clean branch (merge-tree MERGEABLE) -> exit 0"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID"; run 2>&1) || rc=$?
assert_rc "mergeable rc=0" "0" "$rc"

echo "TEST: conflicting branch (merge-tree CONFLICTING) -> exit 1 + helpful stderr"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID"; run 2>&1) || rc=$?
assert_rc "conflicting rc=1" "1" "$rc"
assert_contains "stderr mentions CONFLICTING" "CONFLICTING state" "$out"
assert_contains "stderr suggests inspect"     "gh pr view"        "$out"
assert_contains "stderr names bypass var"     "SKIP_PR_MERGEABLE"  "$out"

echo "TEST: SKIP_PR_MERGEABLE=1 short-circuits even on a conflicting branch"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export SKIP_PR_MERGEABLE=1 FAKE_GH_HEAD="$CONFLICT_OID"; run 2>&1) || rc=$?
assert_rc "skip rc=0" "0" "$rc"
assert_contains "stderr explains skip" "SKIP_PR_MERGEABLE=1" "$out"

echo "TEST: multi-line stdin drained without deadlock"
rc=0
out=$(
    # shellcheck disable=SC2030,SC2031,SC2164
    cd "$REPO" || exit 99
    # shellcheck disable=SC2030,SC2031
    export GH_CMD="$FAKE_GH" FAKE_GH_HEAD="$CLEAN_OID"
    printf 'a b c d\ne f g h\n' | bash "$HOOK" 2>&1
) || rc=$?
assert_rc "multi-line stdin rc=0" "0" "$rc"

echo "TEST: stale CONFLICTING (base merged into local head, clean tree) -> exit 0"
(
    cd "$REPO" || exit 99
    git checkout -q feat/test
    printf 'resolved\n' > r; git add r; git commit -q -m resolved
    git update-ref refs/remotes/origin/main "$(git rev-parse main)"
)
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID"; run 2>&1) || rc=$?
assert_rc "stale-conflicting rc=0" "0" "$rc"
assert_contains "stderr explains stale allow" "provably stale" "$out"
assert_contains "stderr allows the push" "Allowing the push" "$out"
RESOLVED_OID=$(git -C "$REPO" rev-parse feat/test)

echo "TEST: CONFLICTING with base NOT merged into local head -> exit 1 + recovery"
(
    cd "$REPO" || exit 99
    git checkout -q feat/conflict
)
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID"; run 2>&1) || rc=$?
assert_rc "not-ancestor rc=1" "1" "$rc"
assert_contains "stderr names sanctioned recovery" "Sanctioned recovery"   "$out"
assert_contains "stderr shows merge command"        "git merge origin/main" "$out"
(
    cd "$REPO" || exit 99
    git checkout -q feat/test
)

echo "TEST: stale-looking CONFLICTING but pushed tree carries conflict markers -> exit 1"
(
    cd "$REPO" || exit 99
    git checkout -q feat/test
    printf '<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> branch\n' > mc.txt
    git add mc.txt; git commit -q -m markers
)
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID"; run 2>&1) || rc=$?
assert_rc "markers-present rc=1" "1" "$rc"
assert_contains "stderr names sanctioned recovery" "Sanctioned recovery" "$out"

echo "TEST: stale-looking CONFLICTING but the conflict-marker git diff fails -> exit 1"
(
    cd "$REPO" || exit 99
    git checkout -q -B feat/difffail "$RESOLVED_OID"
)
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID" FAKE_GIT_DIFF_FAIL=1; run 2>&1) || rc=$?
assert_rc "diff-fails rc=1" "1" "$rc"
assert_contains "stderr names sanctioned recovery" "Sanctioned recovery" "$out"

echo "TEST: stale-looking CONFLICTING but refreshing origin/<base> (git fetch) fails -> exit 1"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CONFLICT_OID" FAKE_GIT_FETCH_FAIL=1; run 2>&1) || rc=$?
assert_rc "fetch-fails rc=1" "1" "$rc"
assert_contains "stderr names sanctioned recovery" "Sanctioned recovery" "$out"
(
    cd "$REPO" || exit 99
    git checkout -q feat/test
)

hook_case() {
    local n="$1" want="$2" ref="$3" rc=0
    shift 3
    git -C "$REPO" checkout -q "$ref" || { fail "$n" "cannot check out $ref"; return; }
    # shellcheck disable=SC2030,SC2031,SC2163
    out=$(export FAKE_GH_HEAD="$CONFLICT_OID"; [ $# -eq 0 ] || export "$@"; run 2>&1) || rc=$?
    assert_rc "$n" "$want" "$rc"
}

echo "TEST: resolved head, base moved since the resolution"
(
    cd "$REPO" || exit 99
    git checkout -q -b feat/resolved main
    printf 'a\nBOTH\nc\n' > f; git commit -q -am resolved
    git checkout -q -b feat/resolved-markers
    printf '<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> branch\n' > mc2.txt
    git add mc2.txt; git commit -q -m markers
    git checkout -q -b feat/resolved-long-markers feat/resolved
    printf '<<<<<<<<< HEAD\nours\n=========\ntheirs\n>>>>>>>>> branch\n' > mc3.txt
    git add mc3.txt; git commit -q -m long-markers
    git checkout -q -b moved-unrelated main
    echo u > unrelated; git add unrelated; git commit -q -m unrelated
    git update-ref refs/remotes/origin/main HEAD
)
hook_case "base moved in an unrelated file -> allowed" 0 feat/resolved
assert_contains "unrelated-move allow says provably stale" "provably stale" "$out"
hook_case "base moved, pushed change has markers -> refused" 1 feat/resolved-markers
hook_case "base moved, pushed change has longer markers -> refused" 1 feat/resolved-long-markers
git -C "$REPO" config color.diff always
hook_case "base moved, markers in a colored diff -> refused" 1 feat/resolved-markers
git -C "$REPO" config --unset color.diff
hook_case "base moved, fetch fails -> refused" 1 feat/resolved FAKE_GIT_FETCH_FAIL=1
hook_case "base moved, merge test errors -> refused" 1 feat/resolved FAKE_GIT_MERGE_TREE_RC=2
hook_case "base moved, git without merge-tree --write-tree -> refused" 1 feat/resolved FAKE_GIT_MERGE_TREE_RC=128

echo "TEST: the pushed head is judged, not the checked-out one"
RES_OID=$(git -C "$REPO" rev-parse feat/resolved)
hook_case "clean pushed head, conflicting checkout -> allowed" 0 feat/conflict PRE_COMMIT_TO_REF="$RES_OID"

(
    cd "$REPO" || exit 99
    git checkout -q -b moved-same-line main
    printf 'a\nAGAIN\nc\n' > f; git commit -q -am again
    git update-ref refs/remotes/origin/main HEAD
)
hook_case "base moved on the same line -> refused" 1 feat/resolved
assert_contains "same-line refusal names the conflict test" "merge-tree --write-tree origin/main" "$out"
(
    cd "$REPO" || exit 99
    git update-ref refs/remotes/origin/main main
)
hook_case "the fetch brings a conflicting base -> refused" 1 feat/resolved FAKE_GIT_FETCH_MOVES_TO="$(git -C "$REPO" rev-parse moved-same-line)"
(
    cd "$REPO" || exit 99
    git update-ref refs/remotes/origin/main main
)
hook_case "conflicting pushed head, clean checkout -> refused" 1 feat/resolved PRE_COMMIT_TO_REF="$CONFLICT_OID"
hook_case "merge test errors, base IS an ancestor -> ancestor fallback allows" 0 feat/resolved FAKE_GIT_MERGE_TREE_RC=128
git -C "$REPO" checkout -q feat/test

ts() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
NOW=$(date +%s)
T_RECENT=$(ts $((NOW - 300)))
T_OLD=$(ts $((NOW - 2400)))
echo "TEST: CI started 5m ago, 3 checks IN PROGRESS -> WARN, still rc=0"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="3|$T_RECENT"; run 2>&1) || rc=$?
assert_rc "recent+running rc=0" "0" "$rc"
assert_contains "recent+running warns" "ONE push" "$out"

echo "TEST: control — checks only QUEUED (none in progress) -> silent, a re-push replaces them for free"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="0|"; run 2>&1) || rc=$?
assert_rc "queued-only rc=0" "0" "$rc"
if grepq "$out" -F "ONE push"; then fail "queued-only stays silent" "$out"; else pass "queued-only stays silent"; fi

echo "TEST: running check with no usable startedAt -> silent (fail open)"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="2|"; run 2>&1) || rc=$?
assert_rc "no-startedAt rc=0" "0" "$rc"
if grepq "$out" -F "ONE push"; then fail "no-startedAt stays silent" "$out"; else pass "no-startedAt stays silent"; fi

echo "TEST: PUSH_WARN_MINUTES=08 (octal-looking) and =abc do not crash -> WARN, rc=0"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="3|$T_RECENT" PUSH_WARN_MINUTES=08; run 2>&1) || rc=$?
assert_rc "octal-minutes rc=0" "0" "$rc"
assert_contains "octal-minutes warns" "ONE push" "$out"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="3|$T_RECENT" PUSH_WARN_MINUTES=abc; run 2>&1) || rc=$?
assert_rc "junk-minutes rc=0" "0" "$rc"
assert_contains "junk-minutes falls back to 15 and warns" "ONE push" "$out"

echo "TEST: control — all finished, or CI started 40m ago -> silent"
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="0|$T_RECENT"; run 2>&1) || rc=$?
assert_rc "finished rc=0" "0" "$rc"
if grepq "$out" -F "ONE push"; then fail "finished stays silent" "$out"; else pass "finished stays silent"; fi
rc=0
# shellcheck disable=SC2030,SC2031
out=$(export FAKE_GH_HEAD="$CLEAN_OID" FAKE_GH_ROLLUP="3|$T_OLD"; run 2>&1) || rc=$?
assert_rc "old rc=0" "0" "$rc"
if grepq "$out" -F "ONE push"; then fail "old start stays silent" "$out"; else pass "old start stays silent"; fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
