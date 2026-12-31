#!/usr/bin/env bash
# Smoke test for scripts/handover/auto-commit.sh.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_UNDER_TEST="$SCRIPT_DIR/auto-commit.sh"

if [ ! -x "$SCRIPT_UNDER_TEST" ] && [ ! -f "$SCRIPT_UNDER_TEST" ]; then
    echo "ERR test: $SCRIPT_UNDER_TEST not found" >&2
    exit 2
fi

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body is reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS: $name"
        PASS=$((PASS+1))
    else
        echo "  FAIL: $name"
        echo "    expected: $expected"
        echo "    actual:   $actual"
        FAIL=$((FAIL+1))
    fi
}

assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -- "$needle"; then
        echo "  PASS: $name"
        PASS=$((PASS+1))
    else
        echo "  FAIL: $name"
        echo "    needle missing: $needle"
        echo "    haystack: $haystack"
        FAIL=$((FAIL+1))
    fi
}

assert_branch_exists() {
    local name="$1" repo="$2" branch="$3"
    if git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; then
        echo "  PASS: $name"
        PASS=$((PASS+1))
    else
        echo "  FAIL: $name (branch $branch missing in $repo)"
        FAIL=$((FAIL+1))
    fi
}

assert_remote_branch_exists() {
    local name="$1" origin="$2" branch="$3"
    if git -C "$origin" show-ref --verify --quiet "refs/heads/$branch"; then
        echo "  PASS: $name"
        PASS=$((PASS+1))
    else
        echo "  FAIL: $name (branch $branch missing on origin)"
        FAIL=$((FAIL+1))
    fi
}

TMP_ROOT=$(mktemp -d)
if command -v cygpath >/dev/null 2>&1; then
    TMP_ROOT=$(cygpath -m "$TMP_ROOT")
fi
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
echo "test: TMP_ROOT=$TMP_ROOT"
SLUG="dpz$$"

HIMMEL_FAKE="$TMP_ROOT/himmel"
HANDOVER_ORIGIN="$TMP_ROOT/handover-origin.git"
HANDOVER_REPO="$TMP_ROOT/handover"

mkdir -p "$HIMMEL_FAKE"
(
    cd "$HIMMEL_FAKE"
    git init -q
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init himmel"
)

git init -q --bare "$HANDOVER_ORIGIN"

(
    cd "$TMP_ROOT"
    git clone -q "$HANDOVER_ORIGIN" handover
    cd handover
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init handover"
    git -c user.email=t@test.com -c user.name=test push -q origin main 2>/dev/null \
      || git -c user.email=t@test.com -c user.name=test push -q origin HEAD:main
    git branch -m main 2>/dev/null || true
)

mkdir -p "$HANDOVER_REPO/handovers/$SLUG"

run_auto_commit() {
    (
        cd "$HIMMEL_FAKE"
        # shellcheck disable=SC2030  # subshell-scoped export is intentional
        export HANDOVER_DIR="$HANDOVER_REPO/handovers"
        env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
            GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
            bash "$SCRIPT_UNDER_TEST" "$@"
    )
}

echo "TEST: branch creation from ticket-tagged message"

echo "first content" > "$HANDOVER_REPO/handovers/$SLUG/notes.md"
out=$(run_auto_commit "ACME-140 add notes" 2>&1) || echo "  auto-commit exited non-zero"
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_contains "creates handover/ACME-140 branch" \
    "handover/ACME-140-add-notes" "$out"
assert_branch_exists "branch exists locally" "$HANDOVER_REPO" "handover/ACME-140-add-notes"
assert_remote_branch_exists "branch pushed to origin" "$HANDOVER_ORIGIN" "handover/ACME-140-add-notes"

echo "TEST: idempotent reuse"

git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"

echo "more content" > "$HANDOVER_REPO/handovers/$SLUG/notes.md"
out=$(run_auto_commit "ACME-140 add more notes" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_contains "reuses prefix on second invocation" "handover/ACME-140-" "$out"

echo "exact same message" > "$HANDOVER_REPO/handovers/$SLUG/notes.md"
out=$(run_auto_commit "ACME-140 add more notes" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_contains "exact-msg re-run reuses same branch" "handover/ACME-140-add-more-notes" "$out"

echo "TEST: untagged message session fallback"

today=$(date -u +%Y-%m-%d)
git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"
echo "untagged content" > "$HANDOVER_REPO/handovers/$SLUG/freeform.md"
out=$(run_auto_commit "freeform thought" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_contains "session fallback branch" "handover/session-$today" "$out"
assert_branch_exists "session branch exists locally" "$HANDOVER_REPO" "handover/session-$today"

echo "TEST: HANDOVER_DIRECT_MAIN=1"

git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"
before_branch=$(git -C "$HANDOVER_REPO" rev-parse --abbrev-ref HEAD)
echo "direct content" > "$HANDOVER_REPO/handovers/$SLUG/direct.md"
out=$(
    cd "$HIMMEL_FAKE"
    # shellcheck disable=SC2030,SC2031  # subshell-scoped export is intentional
    export HANDOVER_DIR="$HANDOVER_REPO/handovers"
    env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
        GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
        HANDOVER_DIRECT_MAIN=1 \
        bash "$SCRIPT_UNDER_TEST" --no-push "ACME-140 direct test" 2>&1
)
printf '%s\n' "$out" | awk '{print "  > "$0}'
after_branch=$(git -C "$HANDOVER_REPO" rev-parse --abbrev-ref HEAD)
assert_eq "direct-main preserves current branch" "$before_branch" "$after_branch"
assert_contains "no branch creation log" "committed" "$out"

echo "TEST: --no-push skips push"

git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"
echo "nopush content" > "$HANDOVER_REPO/handovers/$SLUG/nopush.md"
out=$(run_auto_commit --no-push "ACME-999 nopush check" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
if grepq "$out" "auto-commit: pushed."; then
    echo "  FAIL: --no-push pushed anyway"
    FAIL=$((FAIL+1))
else
    echo "  PASS: --no-push did not push"
    PASS=$((PASS+1))
fi
if git -C "$HANDOVER_ORIGIN" show-ref --verify --quiet "refs/heads/handover/ACME-999-nopush-check"; then
    echo "  FAIL: --no-push leaked branch to origin"
    FAIL=$((FAIL+1))
else
    echo "  PASS: --no-push branch absent from origin"
    PASS=$((PASS+1))
fi

echo "TEST: --dry-run touches nothing"

git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"
sha_before=$(git -C "$HANDOVER_REPO" rev-parse HEAD)
echo "dryrun content" > "$HANDOVER_REPO/handovers/$SLUG/dryrun.md"
out=$(run_auto_commit --dry-run "ACME-998 dry run" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
sha_after=$(git -C "$HANDOVER_REPO" rev-parse HEAD)
assert_eq "--dry-run leaves HEAD untouched" "$sha_before" "$sha_after"
assert_contains "--dry-run announces target branch" \
    "handover/ACME-998-dry-run" "$out"

rm -f "$HANDOVER_REPO/handovers/$SLUG/dryrun.md"

echo "TEST: cross-machine resume — origin has unfetched branch"

WORKER_REPO="$TMP_ROOT/worker"
git clone -q "$HANDOVER_ORIGIN" "$WORKER_REPO"
(
    cd "$WORKER_REPO"
    git checkout -q -b handover/ACME-777-cross-machine
    mkdir -p handovers/$SLUG
    echo "from worker" > handovers/$SLUG/worker.md
    git -c user.email=t@test.com -c user.name=test add handovers/$SLUG/worker.md
    git -c user.email=t@test.com -c user.name=test commit -q -m "handover: ACME-777 worker seed"
    git -c user.email=t@test.com -c user.name=test push -q -u origin handover/ACME-777-cross-machine
)

if git -C "$HANDOVER_REPO" rev-parse --verify --quiet "refs/remotes/origin/handover/ACME-777-cross-machine" >/dev/null 2>&1; then
    echo "  WARN: precondition failed — origin/<branch> already fetched; test result will be less meaningful"
fi

git -C "$HANDOVER_REPO" checkout -q main 2>/dev/null \
  || git -C "$HANDOVER_REPO" checkout -q master 2>/dev/null \
  || true
mkdir -p "$HANDOVER_REPO/handovers/$SLUG"
echo "from primary" > "$HANDOVER_REPO/handovers/$SLUG/cross-machine-add.md"

out=$(run_auto_commit "ACME-777 cross machine" 2>&1)
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_contains "fetches + tracks origin branch" \
    "handover/ACME-777-cross-machine" "$out"
assert_branch_exists "tracking branch exists locally" \
    "$HANDOVER_REPO" "handover/ACME-777-cross-machine"

if git -C "$HANDOVER_REPO" log --oneline handover/ACME-777-cross-machine -- handovers/$SLUG/worker.md 2>/dev/null | grep -q "."; then
    echo "  PASS: tracked branch contains worker seed commit"
    PASS=$((PASS+1))
else
    echo "  FAIL: tracked branch missing worker seed commit (suggests fetch+track didn't happen)"
    FAIL=$((FAIL+1))
fi

echo "TEST: ACME-571 single-writer marker"

assert_rc() {
    local name="$1" exp="$2" act="$3"
    if [ "$exp" = "$act" ]; then
        echo "  PASS: $name"
        PASS=$((PASS+1))
    else
        echo "  FAIL: $name (expected rc $exp, got $act)"
        FAIL=$((FAIL+1))
    fi
}

SW_ORIGIN="$TMP_ROOT/sw-origin.git"
SW_REPO="$TMP_ROOT/sw"
git init -q --bare "$SW_ORIGIN"
(
    cd "$TMP_ROOT"
    git clone -q "$SW_ORIGIN" sw
    cd sw
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init sw"
    git -c user.email=t@test.com -c user.name=test push -q origin main 2>/dev/null \
      || git -c user.email=t@test.com -c user.name=test push -q origin HEAD:main
    git branch -m main 2>/dev/null || true
    git remote set-head origin main 2>/dev/null || true
)

run_sw_auto_commit() {
    (
        cd "$HIMMEL_FAKE"
        # shellcheck disable=SC2030,SC2031  # subshell-scoped export is intentional
        export HANDOVER_DIR="$SW_REPO/handovers"
        env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
            GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
            bash "$SCRIPT_UNDER_TEST" "$@"
    )
}

sw_prepare() {
    local branch="$1"
    git -C "$SW_REPO" checkout -q main
    git -C "$SW_REPO" checkout -q -- . 2>/dev/null || true
    git -C "$SW_REPO" clean -fdq
    if [ "$branch" != "main" ]; then
        git -C "$SW_REPO" checkout -q -B "$branch"
    fi
    : > "$SW_REPO/.single-writer"
    mkdir -p "$SW_REPO/handovers/$SLUG"
}

sw_prepare main
echo "sw happy" > "$SW_REPO/handovers/$SLUG/sw1.md"
rc=0; out=$(run_sw_auto_commit --no-push "ACME-571 happy" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw1: happy path exits 0" "0" "$rc"
assert_eq "sw1: lands on main" "main" "$(git -C "$SW_REPO" rev-parse --abbrev-ref HEAD)"
sw1_handover_refs=$(git -C "$SW_REPO" for-each-ref --format='%(refname)' refs/heads/handover 2>/dev/null)
if [ -z "$sw1_handover_refs" ]; then
    echo "  PASS: sw1: no handover/* branch created"; PASS=$((PASS+1))
else
    echo "  FAIL: sw1: handover branch created: $sw1_handover_refs"; FAIL=$((FAIL+1))
fi
assert_contains "sw1: commit subject is a handover commit" "handover:" "$(git -C "$SW_REPO" log -1 --pretty=%s)"

sw_prepare main
git -C "$SW_REPO" branch -q --set-upstream-to=origin/main main
echo "sw push" > "$SW_REPO/handovers/$SLUG/sw8.md"
rc=0
out=$(
    cd "$HIMMEL_FAKE"
    # shellcheck disable=SC2030,SC2031  # subshell-scoped export is intentional
    export HANDOVER_DIR="$SW_REPO/handovers"
    env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
        GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
        /bin/bash "$SCRIPT_UNDER_TEST" "ACME-571 push" 2>&1
) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw8: single-writer push under /bin/bash exits 0" "0" "$rc"
assert_eq "sw8: remote main equals local main" "$(git -C "$SW_REPO" rev-parse main)" "$(git -C "$SW_ORIGIN" rev-parse main)"
assert_eq "sw8: remote main contains the new note" "sw push" "$(git -C "$SW_ORIGIN" show "main:handovers/$SLUG/sw8.md")"

sw_prepare handover/ACME-571-x
echo "sw parked" > "$SW_REPO/handovers/$SLUG/sw2.md"
sw2_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0; out=$(run_sw_auto_commit --no-push "ACME-571 parked" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw2: parked refuses with exit 7" "7" "$rc"
assert_contains "sw2: error names the checkout fix" "checkout" "$out"
assert_eq "sw2: no commit created (HEAD unchanged)" "$sw2_before" "$(git -C "$SW_REPO" rev-parse HEAD)"

sw_prepare handover/ACME-571-x
sw3_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0; out=$(run_sw_auto_commit --no-push "ACME-571 noop" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw3: no-op on parked repo exits 0" "0" "$rc"
assert_contains "sw3: reports nothing to do" "nothing to do" "$out"
assert_eq "sw3: HEAD unchanged" "$sw3_before" "$(git -C "$SW_REPO" rev-parse HEAD)"

sw_prepare handover/ACME-571-x
echo "sw escape" > "$SW_REPO/handovers/$SLUG/sw4.md"
sw4_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0
out=$(
    cd "$HIMMEL_FAKE"
    # shellcheck disable=SC2030,SC2031  # subshell-scoped export is intentional
    export HANDOVER_DIR="$SW_REPO/handovers"
    env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
        GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
        HANDOVER_DIRECT_MAIN=1 \
        bash "$SCRIPT_UNDER_TEST" --no-push "ACME-571 escape" 2>&1
) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw4: escape hatch exits 0 (not 7)" "0" "$rc"
assert_eq "sw4: stays on the feature branch" "handover/ACME-571-x" "$(git -C "$SW_REPO" rev-parse --abbrev-ref HEAD)"
if [ "$sw4_before" != "$(git -C "$SW_REPO" rev-parse HEAD)" ]; then
    echo "  PASS: sw4: commit landed on the feature branch"; PASS=$((PASS+1))
else
    echo "  FAIL: sw4: no commit landed"; FAIL=$((FAIL+1))
fi

sw_prepare main
echo "sw dry happy" > "$SW_REPO/handovers/$SLUG/sw5.md"
sw5_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0; out=$(run_sw_auto_commit --dry-run --no-push "ACME-571 dry happy" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw5: dry-run happy exits 0" "0" "$rc"
assert_contains "sw5: dry-run names .single-writer trigger" ".single-writer" "$out"
if grepq "$out" "HANDOVER_DIRECT_MAIN"; then
    echo "  FAIL: sw5: dry-run mislabels trigger as HANDOVER_DIRECT_MAIN"; FAIL=$((FAIL+1))
else
    echo "  PASS: sw5: dry-run does not mislabel the trigger"; PASS=$((PASS+1))
fi
assert_eq "sw5: dry-run leaves HEAD untouched" "$sw5_before" "$(git -C "$SW_REPO" rev-parse HEAD)"

sw_prepare handover/ACME-571-x
echo "sw dry parked" > "$SW_REPO/handovers/$SLUG/sw6.md"
sw6_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0; out=$(run_sw_auto_commit --dry-run --no-push "ACME-571 dry parked" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw6: dry-run parked exits 0" "0" "$rc"
assert_contains "sw6: dry-run reveals the refusal" "would REFUSE (exit 7)" "$out"
assert_eq "sw6: dry-run leaves HEAD untouched" "$sw6_before" "$(git -C "$SW_REPO" rev-parse HEAD)"

sw_prepare handover/ACME-571-x
git -C "$SW_REPO" remote set-head origin -d >/dev/null 2>&1 \
  || git -C "$SW_REPO" update-ref -d refs/remotes/origin/HEAD 2>/dev/null || true
echo "sw failopen" > "$SW_REPO/handovers/$SLUG/sw7.md"
sw7_before=$(git -C "$SW_REPO" rev-parse HEAD)
rc=0; out=$(run_sw_auto_commit --no-push "ACME-571 failopen" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "sw7: fail-open does not refuse or abort (exit 0)" "0" "$rc"
assert_eq "sw7: fail-open commits on the current branch" "handover/ACME-571-x" "$(git -C "$SW_REPO" rev-parse --abbrev-ref HEAD)"
if [ "$sw7_before" != "$(git -C "$SW_REPO" rev-parse HEAD)" ]; then
    echo "  PASS: sw7: commit landed (fail-open)"; PASS=$((PASS+1))
else
    echo "  FAIL: sw7: no commit landed"; FAIL=$((FAIL+1))
fi
assert_contains "sw7: warns about unresolvable origin/HEAD" "could not resolve origin/HEAD" "$out"

echo "TEST: ACME-1830/1831 worker-split guard"

LS_ORIGIN="$TMP_ROOT/ls-origin.git"
LS_REPO="$TMP_ROOT/ls"
git init -q --bare "$LS_ORIGIN"
(
    cd "$TMP_ROOT"
    git clone -q "$LS_ORIGIN" ls
    cd ls
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init ls"
    git -c user.email=t@test.com -c user.name=test push -q origin main 2>/dev/null \
      || git -c user.email=t@test.com -c user.name=test push -q origin HEAD:main
    git branch -m main 2>/dev/null || true
)
mkdir -p "$LS_REPO/handovers/$SLUG"

run_ls_auto_commit() {
    (
        cd "$HIMMEL_FAKE"
        # shellcheck disable=SC2030,SC2031  # subshell-scoped export is intentional
        export HANDOVER_DIR="$LS_REPO/handovers"
        env GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@test.com \
            GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@test.com \
            "$@"
    )
}

ls_prepare() {
    git -C "$LS_REPO" checkout -q main
    git -C "$LS_REPO" reset -q --hard HEAD
    git -C "$LS_REPO" clean -fdq
    mkdir -p "$LS_REPO/handovers/$SLUG"
}

ls_prepare
echo "state" > "$LS_REPO/handovers/$SLUG/ACME-654-dispatch-session-25.md"
echo "orders" > "$LS_REPO/handovers/$SLUG/ACME-654-dispatch-session-26.md"
ls1_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 worker split" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls1: two never-committed siblings refuses with exit 8" "8" "$rc"
assert_contains "ls1: names both files" "session-25.md" "$out"
assert_contains "ls1: names both files (2)" "session-26.md" "$out"
assert_eq "ls1: no commit created (HEAD unchanged)" "$ls1_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls2_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit env HANDOVER_WORKER_SPLIT_OK=1 bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 worker split override" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls2: HANDOVER_WORKER_SPLIT_OK=1 overrides, commits (exit 0)" "0" "$rc"
if [ "$ls2_before" != "$(git -C "$LS_REPO" rev-parse HEAD)" ]; then
    echo "  PASS: ls2: commit landed"; PASS=$((PASS+1))
else
    echo "  FAIL: ls2: no commit landed"; FAIL=$((FAIL+1))
fi

ls_prepare
echo "worker n-1, already closed" > "$LS_REPO/handovers/$SLUG/foo-1.md"
run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 worker n-1" >/dev/null 2>&1
echo "worker n" > "$LS_REPO/handovers/$SLUG/foo-2.md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 worker n" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls3: sibling with commit history never trips the guard" "0" "$rc"

ls_prepare
echo "series A" > "$LS_REPO/handovers/$SLUG/series-a-2.md"
echo "series B" > "$LS_REPO/handovers/$SLUG/series-b-2.md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 two series" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls4: two different series in one commit does not trip the guard" "0" "$rc"

ls_prepare
echo "state" > "$LS_REPO/handovers/$SLUG/ACME-999-x-5.md"
echo "orders" > "$LS_REPO/handovers/$SLUG/ACME-999-x-6.md"
ls5_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --dry-run --no-push "ACME-999 dry split" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls5: dry-run exits 0" "0" "$rc"
assert_contains "ls5: dry-run reveals the refusal" "would REFUSE (exit 8)" "$out"
assert_eq "ls5: dry-run leaves HEAD untouched" "$ls5_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls_prepare
ls6_first="$LS_REPO/handovers/$SLUG/retry-session-25.md"
echo "state from failed commit" > "$ls6_first"
git -C "$LS_REPO" add -- "$ls6_first"
echo "orders from retry" > "$LS_REPO/handovers/$SLUG/retry-session-26.md"
ls6_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 staged retry" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls6: staged retry refuses with exit 8" "8" "$rc"
assert_contains "ls6: staged retry names first file" "retry-session-25.md" "$out"
assert_contains "ls6: staged retry names second file" "retry-session-26.md" "$out"
assert_eq "ls6: staged retry creates no commit" "$ls6_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls_prepare
echo "worker one" > "$LS_REPO/handovers/$SLUG/unnumbered-series.md"
echo "worker two" > "$LS_REPO/handovers/$SLUG/unnumbered-series-2.md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 unnumbered worker one" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls7: unnumbered worker 1 plus worker 2 refuses" "8" "$rc"
assert_contains "ls7: names unnumbered worker 1" "unnumbered-series.md" "$out"
assert_contains "ls7: names numbered worker 2" "unnumbered-series-2.md" "$out"

ls_prepare
mkdir -p "$LS_REPO/handovers/$SLUG/ticket-a" "$LS_REPO/handovers/$SLUG/ticket-b"
echo "ticket A" > "$LS_REPO/handovers/$SLUG/ticket-a/next-session-2.md"
echo "ticket B" > "$LS_REPO/handovers/$SLUG/ticket-b/next-session-3.md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 separate dirs" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls8: same stem in separate parent dirs commits" "0" "$rc"

ls_prepare
ls9_dir="$LS_REPO/handovers/$SLUG/"$'line\nbreak'
mkdir -p "$ls9_dir"
echo "state" > "$ls9_dir/newline-session-7.md"
echo "orders" > "$ls9_dir/newline-session-8.md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-654 newline path" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls9: newline parent path refuses with exit 8" "8" "$rc"
assert_contains "ls9: names first newline-path file" "newline-session-7.md" "$out"
assert_contains "ls9: names second newline-path file" "newline-session-8.md" "$out"

ls_prepare
echo "unrelated vault note" > "$LS_REPO/foo.md"
echo "unrelated vault note, later" > "$LS_REPO/foo-2.md"
git -C "$LS_REPO" add -- foo.md foo-2.md
echo "real worker" > "$LS_REPO/handovers/$SLUG/ACME-1839-real-worker.md"
ls10_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-1839 out-of-root collision" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls10: out-of-root stem collision does not trip the guard" "0" "$rc"
if [ "$ls10_before" != "$(git -C "$LS_REPO" rev-parse HEAD)" ]; then
    echo "  PASS: ls10: commit landed"; PASS=$((PASS+1))
else
    echo "  FAIL: ls10: no commit landed"; FAIL=$((FAIL+1))
fi

ls_prepare
echo "unrelated vault note" > "$LS_REPO/bar.md"
echo "unrelated vault note, later" > "$LS_REPO/bar-2.md"
git -C "$LS_REPO" add -- bar.md bar-2.md
echo "state" > "$LS_REPO/handovers/$SLUG/ACME-1839-inroot-25.md"
echo "orders" > "$LS_REPO/handovers/$SLUG/ACME-1839-inroot-26.md"
ls11_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-1839 in-root still fires" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls11: in-root collision still refuses with exit 8" "8" "$rc"
assert_contains "ls11: names first in-root file" "inroot-25.md" "$out"
assert_contains "ls11: names second in-root file" "inroot-26.md" "$out"
assert_eq "ls11: no commit created (HEAD unchanged)" "$ls11_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls_prepare
echo "note for 1830" > "$LS_REPO/handovers/$SLUG/ACME-1830.md"
echo "note for 1831" > "$LS_REPO/handovers/$SLUG/ACME-1831.md"
ls12_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-1830 and ACME-1831 notes" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls12: bare ticket-ID filenames do not trip the guard" "0" "$rc"
if [ "$ls12_before" != "$(git -C "$LS_REPO" rev-parse HEAD)" ]; then
    echo "  PASS: ls12: commit landed"; PASS=$((PASS+1))
else
    echo "  FAIL: ls12: no commit landed"; FAIL=$((FAIL+1))
fi

ls_prepare
echo "worker 25" > "$LS_REPO/handovers/$SLUG/foo-25.md"
echo "worker 26" > "$LS_REPO/handovers/$SLUG/foo-26.md"
ls13_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "foo split worker" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls13: lowercase bare-stem siblings still refuse with exit 8" "8" "$rc"
assert_contains "ls13: names first bare-stem file" "foo-25.md" "$out"
assert_contains "ls13: names second bare-stem file" "foo-26.md" "$out"
assert_eq "ls13: no commit created (HEAD unchanged)" "$ls13_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls_prepare
echo "worker 1" > "$LS_REPO/handovers/$SLUG/foo.md"
echo "worker 2" > "$LS_REPO/handovers/$SLUG/foo-2.md"
ls14_before=$(git -C "$LS_REPO" rev-parse HEAD)
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "foo unnumbered split worker" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls14: unnumbered worker-1 plus worker-2 bare stem still refuses" "8" "$rc"
assert_eq "ls14: no commit created (HEAD unchanged)" "$ls14_before" "$(git -C "$LS_REPO" rev-parse HEAD)"

ls_prepare
echo "someone else's staged note" > "$LS_REPO/other-note.md"
git -C "$LS_REPO" add -- other-note.md
echo "own note" > "$LS_REPO/handovers/$SLUG/own [1].md"
rc=0; out=$(run_ls_auto_commit bash "$SCRIPT_UNDER_TEST" --no-push "ACME-2000 own paths only" 2>&1) || rc=$?
printf '%s\n' "$out" | awk '{print "  > "$0}'
assert_rc "ls15: commits with another session's file staged" "0" "$rc"
assert_eq "ls15: the commit holds only the handover file" "handovers/$SLUG/own [1].md" "$(git -C "$LS_REPO" show --name-only --pretty=format: HEAD)"
assert_eq "ls15: the other staged file stays staged" "other-note.md" "$(git -C "$LS_REPO" diff --cached --name-only)"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
