#!/usr/bin/env bash
# evidence: a test run on another machine gives no result when the copy of its programs differs from the source or one of their links leads through a place where tests may write, and timed jobs that one kind of test leaves are gone before the next kind starts and the checkout is measured; all over stand-ins for the machine and its user.
# verify: feature
# mutate: scripts/cr/pr-check-offbox-keeper.sh::found+=$(timed_jobs -delete)
# not-shown: a run on a real Google machine or Boat sandbox, with a second user, cron and at; the pull request names those runs (https://github.com/yotamleo-org/Himmel)
# not-shown: the modes of the programs, the setup's git settings and a run in which every suite is skipped, which scripts/cr/test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/cr/pr-check-offbox-keeper.sh ] || fail no-keeper

case_dir="$(mktemp -d "${HOME:?}/ev-13775.XXXXXX")" || fail setup-scratch # prim-ok: the checked program refuses the place of the sandbox's TMPDIR
trap 'rm -rf "$case_dir"' EXIT

for name in programs-copy programs-way timed-jobs; do
    grep -q "^case_${name//-/_}() {" scripts/cr/test-pr-check-offbox.sh || fail "$name-not-there"
    suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh "$name" 2>&1)"
    rc=$?
    echo "$name: exit $rc"
    grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
    [ "$rc" = 0 ] || fail "$name-exit-$rc"
    grep -q "^PASS $name: " <<<"$suite" || fail "$name-not-shown"
done

echo "EVIDENCE-CLAIM holds"
