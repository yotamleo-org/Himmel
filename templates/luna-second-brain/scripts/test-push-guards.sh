#!/usr/bin/env bash
set -uo pipefail

here="$(cd -- "$(dirname -- "$0")" && pwd)"
TEMPLATE_ROOT="$(cd -- "$here/.." && pwd)"
NOFORCE="$TEMPLATE_ROOT/scripts/hooks/check-no-force-push.sh"
TARGET="$TEMPLATE_ROOT/scripts/hooks/check-push-target.sh"
PASS=0; FAIL=0; TMP_ROOT=""
# shellcheck disable=SC2329,SC2317
cleanup() { [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ] && rm -rf "$TMP_ROOT" 2>/dev/null; return 0; }
trap cleanup EXIT
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "want='$2' got='$3'"; fi; }
assert_ne() { if [ "$2" != "$3" ]; then pass "$1"; else fail "$1" "both are '$2'"; fi; }
assert_has() { if grep -q -F -- "$2" <<< "$3"; then pass "$1"; else fail "$1" "missing: $2 (in: $3)"; fi; }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/push-guards.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }

export HOME="$TMP_ROOT/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR PRE_COMMIT 2>/dev/null || true
git config --global user.email "test@test.invalid"
git config --global user.name "test"
git config --global init.defaultBranch main
git config --global protocol.file.allow always

echo "== Part A: each guard run directly (git's push lines on stdin; empty stdin + PRE_COMMIT_* env) =="
REPO="$TMP_ROOT/repo"
git init -q "$REPO"
git -C "$REPO" commit -q --allow-empty -m c1
git -C "$REPO" commit -q --allow-empty -m c2
git -C "$REPO" commit -q --allow-empty -m c3
SHA_C2=$(git -C "$REPO" rev-parse main~1)
SHA_C3=$(git -C "$REPO" rev-parse main)
git -C "$REPO" checkout -q -b feat/y "$SHA_C2"
git -C "$REPO" commit -q --allow-empty -m divergent
SHA_DIV=$(git -C "$REPO" rev-parse feat/y)
BOGUS_URL="$TMP_ROOT/no-such-remote.git"

run_env() {
    local hook="$1"; shift
    ( cd "$REPO" && env -u PRE_COMMIT -u PRE_COMMIT_FROM_REF -u PRE_COMMIT_TO_REF -u PRE_COMMIT_REMOTE_BRANCH \
        -u PRE_COMMIT_LOCAL_BRANCH -u PRE_COMMIT_REMOTE_NAME -u PRE_COMMIT_REMOTE_URL "$@" bash "$hook" </dev/null 2>&1 )
}
run_stdin() { ( cd "$REPO" && printf '%s\n' "$2" | bash "$1" 2>&1 ); }

echo "TEST: A1 check-no-force-push, empty stdin + PRE_COMMIT_* describing a forced update of main -> refused"
rc=0; out=$(run_env "$NOFORCE" PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C3" PRE_COMMIT_TO_REF="$SHA_DIV" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BOGUS_URL") || rc=$?
assert_eq "A1 rc=1" "1" "$rc"
assert_has "A1 explains" "Force-push to 'main' is not allowed" "$out"

echo "TEST: A2 check-no-force-push, env fast-forward of a feature branch -> allowed"
rc=0; out=$(run_env "$NOFORCE" PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/feat/x PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BOGUS_URL") || rc=$?
assert_eq "A2 rc=0" "0" "$rc"

echo "TEST: A3 check-no-force-push, PRE_COMMIT=1 with no PRE_COMMIT_REMOTE_BRANCH -> refused (fail closed)"
rc=0; out=$(run_env "$NOFORCE" PRE_COMMIT=1) || rc=$?
assert_eq "A3 rc=1" "1" "$rc"
assert_has "A3 says why" "refusing" "$out"

echo "TEST: A3b check-no-force-push, remote tip of main unreadable -> refused (fail closed)"
rc=0; out=$(run_env "$NOFORCE" PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BOGUS_URL") || rc=$?
assert_eq "A3b rc=1" "1" "$rc"
assert_has "A3b says why" "could not read the remote tip" "$out"

echo "TEST: A4 check-no-force-push, empty stdin and no pre-commit env (a no-op push) -> allowed"
rc=0; out=$(run_env "$NOFORCE") || rc=$?
assert_eq "A4 rc=0" "0" "$rc"

echo "TEST: A5 check-no-force-push, stdin path unchanged (forced main refused, fast-forward allowed)"
rc=0; out=$(run_stdin "$NOFORCE" "refs/heads/main $SHA_DIV refs/heads/main $SHA_C3") || rc=$?
assert_eq "A5 stdin force-main rc=1" "1" "$rc"
rc=0; out=$(run_stdin "$NOFORCE" "refs/heads/main $SHA_C3 refs/heads/main $SHA_C2") || rc=$?
assert_eq "A5 stdin ff rc=0" "0" "$rc"

echo "TEST: A6 check-push-target, env push to main -> refused; feature branch -> allowed"
rc=0; out=$(run_env "$TARGET" PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BOGUS_URL") || rc=$?
assert_eq "A6 main rc=1" "1" "$rc"
assert_has "A6 explains" "not allowed" "$out"
rc=0; out=$(run_env "$TARGET" PRE_COMMIT=1 PRE_COMMIT_FROM_REF="$SHA_C2" PRE_COMMIT_TO_REF="$SHA_C3" \
    PRE_COMMIT_REMOTE_BRANCH=refs/heads/feat/x PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL="$BOGUS_URL") || rc=$?
assert_eq "A6 feature rc=0" "0" "$rc"

echo "TEST: A7 check-push-target, PRE_COMMIT=1 with no PRE_COMMIT_REMOTE_BRANCH -> refused (fail closed)"
rc=0; out=$(run_env "$TARGET" PRE_COMMIT=1) || rc=$?
assert_eq "A7 rc=1" "1" "$rc"
assert_has "A7 says why" "refusing" "$out"

echo "TEST: A8 check-push-target, empty stdin and no pre-commit env -> allowed; stdin path unchanged"
rc=0; out=$(run_env "$TARGET") || rc=$?
assert_eq "A8 empty rc=0" "0" "$rc"
rc=0; out=$(run_stdin "$TARGET" "refs/heads/main $SHA_C3 refs/heads/main $SHA_C2") || rc=$?
assert_eq "A8 stdin main rc=1" "1" "$rc"
rc=0; out=$(run_stdin "$TARGET" "refs/heads/feat/x $SHA_C3 refs/heads/feat/x $SHA_C2") || rc=$?
assert_eq "A8 stdin feature rc=0" "0" "$rc"

echo "TEST: A9 the template and repo copies of check-no-force-push keep identical bodies"
REPO_COPY="$TEMPLATE_ROOT/../../scripts/hooks/check-no-force-push.sh"
if [ -f "$REPO_COPY" ]; then
    body() { sed -n '/^set -uo pipefail/,$p' "$1"; }
    if [ "$(body "$NOFORCE")" = "$(body "$REPO_COPY")" ]; then
        pass "A9 bodies identical"
    else
        fail "A9 bodies differ" "diff the two files below their header comments"
    fi
else
    pass "A9 template shipped outside the himmel tree: nothing to compare"
fi

echo "TEST: A10 check-no-force-push, relative call with CDPATH exported, forced update of main -> refused"
mkdir -p "$REPO/rel/hooks" "$REPO/rel/guardrails"
cp "$NOFORCE" "$REPO/rel/hooks/"
cp "$TEMPLATE_ROOT/scripts/guardrails/lib.sh" "$REPO/rel/guardrails/"
rc=0; out=$(cd "$REPO" && printf '%s\n' "refs/heads/main $SHA_DIV refs/heads/main $SHA_C3" \
    | CDPATH=. bash rel/hooks/check-no-force-push.sh 2>&1) || rc=$?
assert_eq "A10 relative call, CDPATH exported, force-main rc=1" "1" "$rc"
assert_has "A10 explains" "Force-push to 'main' is not allowed" "$out"

echo "TEST: A11 check-push-target, relative call with CDPATH exported, push to main -> refused"
cp "$TARGET" "$REPO/rel/hooks/"
rc=0; out=$(cd "$REPO" && printf '%s\n' "refs/heads/main $SHA_C3 refs/heads/main $SHA_C2" \
    | CDPATH=. bash rel/hooks/check-push-target.sh 2>&1) || rc=$?
assert_eq "A11 relative call, CDPATH exported, push to main rc=1" "1" "$rc"
assert_has "A11 explains" "Direct push to 'main' is not allowed" "$out"

echo "TEST: A12 the three commit checks, relative call with CDPATH exported, on a branch -> allowed; on main -> refused for the right reason"
cp "$TEMPLATE_ROOT"/scripts/hooks/check-worktree-isolation.sh "$TEMPLATE_ROOT"/scripts/hooks/check-pr-lane-isolation.sh \
    "$TEMPLATE_ROOT"/scripts/hooks/check-pr-lane-staged.sh "$REPO/rel/hooks/"
mkdir -p "$REPO/docs"; echo x > "$REPO/docs/a.md"; git -C "$REPO" add docs/a.md
for branch in feat/y main; do
    git -C "$REPO" switch -q "$branch"
    for call in check-worktree-isolation.sh check-pr-lane-isolation.sh check-pr-lane-staged.sh; do
        rc=0; out=$(cd "$REPO" && CDPATH=. bash rel/hooks/"$call" docs/a.md 2>&1) || rc=$?
        if [ "$branch" = main ]; then
            assert_eq "A12 $call on main rc=1" "1" "$rc"
            assert_has "A12 $call on main names the branch" "on 'main'" "$out"
        else
            assert_eq "A12 $call on a branch rc=0" "0" "$rc"
        fi
    done
done

echo "TEST: A13 upgrade.sh --check, relative call with CDPATH exported -> same answer as without"
mkdir -p "$TMP_ROOT/old-vault"
printf '{"template":"luna-second-brain","version":"0.1.0"}\n' > "$TMP_ROOT/old-vault/.vault-template.json"
want=$(cd "$TEMPLATE_ROOT" && env -u CDPATH bash scripts/upgrade.sh --check --vault-dir "$TMP_ROOT/old-vault" 2>&1; echo "rc=$?")
out=$(cd "$TEMPLATE_ROOT" && CDPATH=. bash scripts/upgrade.sh --check --vault-dir "$TMP_ROOT/old-vault" 2>&1; echo "rc=$?")
assert_eq "A13 same answer" "$want" "$out"
assert_has "A13 the answer is an answer" "rc=0" "$want"

echo "== Part B: vault built by setup.sh, local bare remote, real pushes through the installed pre-push hook =="
if ! command -v pre-commit >/dev/null 2>&1; then
    fail "B needs pre-commit on PATH" "install pre-commit; the end-to-end rows cannot run without it"
else
    VAULT="$TMP_ROOT/vault"
    REMOTE="$TMP_ROOT/remote.git"
    cp -R "$TEMPLATE_ROOT" "$VAULT"
    { printf 'repos:\n'; sed -n '/^  - repo: local/,$p' "$TEMPLATE_ROOT/.pre-commit-config.yaml"; } > "$VAULT/.pre-commit-config.yaml"
    setup_out=$( cd "$VAULT" && CDPATH=. bash scripts/setup.sh 2>&1 ); setup_rc=$?
    assert_eq "B setup.sh rc=0" "0" "$setup_rc"
    [ "$setup_rc" -eq 0 ] || echo "$setup_out" | tail -20
    git init -q --bare "$REMOTE"
    git -C "$VAULT" remote add origin "$REMOTE"
    rhead() { git --git-dir="$REMOTE" rev-parse --verify --quiet "refs/heads/$1" 2>/dev/null || echo none; }
    push() { CDPATH=. git -C "$VAULT" push "$@" 2>&1; }

    if [ -f "$VAULT/.single-writer" ]; then pass "B vault has the .single-writer marker"; else fail "B vault has the .single-writer marker"; fi
    rc=0; out=$(push origin main) || rc=$?
    assert_eq "B first push of main (new branch) allowed" "0" "$rc"
    base_main=$(rhead main)
    assert_eq "B remote main is the vault main" "$(git -C "$VAULT" rev-parse main)" "$base_main"

    rewritten=$(git -C "$VAULT" commit-tree "main^{tree}" -m rewritten)
    git -C "$VAULT" update-ref refs/heads/main "$rewritten"
    echo "TEST: B1 git push --force origin main (marker present) -> refused, remote main unchanged"
    rc=0; out=$(push --force origin main) || rc=$?
    assert_ne "B1 rc is not 0" "0" "$rc"
    assert_eq "B1 remote main unchanged" "$base_main" "$(rhead main)"
    assert_has "B1 names the force-push" "Force-push to 'main' is not allowed" "$out"
    git -C "$VAULT" update-ref refs/heads/main "$base_main"

    rm -f "$VAULT/.single-writer"
    child=$(git -C "$VAULT" commit-tree "main^{tree}" -p "$base_main" -m child)
    git -C "$VAULT" update-ref refs/heads/main "$child"
    echo "TEST: B2 git push origin main (direct push, marker absent) -> refused, remote main unchanged"
    rc=0; out=$(push origin main) || rc=$?
    assert_ne "B2 rc is not 0" "0" "$rc"
    assert_eq "B2 remote main unchanged" "$base_main" "$(rhead main)"
    assert_has "B2 names the direct push" "Direct push to 'main' is not allowed" "$out"

    echo "TEST: B3 git push --force origin main (marker absent) -> refused, remote main unchanged"
    git -C "$VAULT" update-ref refs/heads/main "$rewritten"
    rc=0; out=$(push --force origin main) || rc=$?
    assert_ne "B3 rc is not 0" "0" "$rc"
    assert_eq "B3 remote main unchanged" "$base_main" "$(rhead main)"

    echo "TEST: B4 ordinary fast-forward push of a non-main branch -> allowed"
    git -C "$VAULT" update-ref refs/heads/main "$base_main"
    rc=0; out=$(push origin "$child:refs/heads/fix/x") || rc=$?
    assert_eq "B4 new branch rc=0" "0" "$rc"
    assert_eq "B4 remote fix/x is the pushed commit" "$child" "$(rhead fix/x)"
    grand=$(git -C "$VAULT" commit-tree "$child^{tree}" -p "$child" -m grandchild)
    rc=0; out=$(push origin "$grand:refs/heads/fix/x") || rc=$?
    assert_eq "B4 fast-forward rc=0" "0" "$rc"
    assert_eq "B4 remote fix/x advanced" "$grand" "$(rhead fix/x)"

    echo "TEST: B5 force push over a remote main this clone has never fetched -> refused, remote main unchanged"
    OTHER="$TMP_ROOT/other"
    git clone -q "$REMOTE" "$OTHER"
    other_tip=$(git -C "$OTHER" commit-tree "main^{tree}" -p "$base_main" -m "someone else")
    git -C "$OTHER" push -q origin "$other_tip:refs/heads/main"
    assert_eq "B5 remote main moved under us" "$other_tip" "$(rhead main)"
    local_only=$(git -C "$VAULT" commit-tree "main^{tree}" -p "$base_main" -m "local only")
    git -C "$VAULT" update-ref refs/heads/main "$local_only"
    touch "$VAULT/.single-writer"
    rc=0; out=$(push --force origin main) || rc=$?
    assert_ne "B5 rc is not 0" "0" "$rc"
    assert_has "B5 refused by the force-push guard" "Force-push to 'main' is not allowed" "$out"
    assert_eq "B5 remote main unchanged" "$other_tip" "$(rhead main)"
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
