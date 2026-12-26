#!/usr/bin/env bash
# evidence: when a test leaves a repository of its own in the checkout on the test machine, or the look for one fails, or a link stands in the checkout's place, git does not measure the checkout again and no test of the run passes; a repository that the test removes again changes nothing; all over stand-ins for the machine and its user.
# verify: fix
# mutate: scripts/cr/pr-check-offbox-keeper.sh::left=$(sudo -n test ! -L "$co" && sudo -n find "$co"
# not-shown: a run on a real test machine, with a second user; the trial run of the last check on a test machine uses this program (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${HOME:?}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

grep -q '^case_left_repository() {' scripts/cr/test-pr-check-offbox.sh || fail left-repository-not-there
suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh left-repository 2>&1)"
rc=$?
echo "left-repository: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "left-repository-exit-$rc"
for row in "control: one that the test removes counts" "a folder: the test is red" "a file: the test is red" "a look that fails: the test is red" "a link for the checkout: the test is red" "a folder: the checkout is not measured"; do
    grep -qxF "PASS left-repository: $row" <<<"$suite" || fail "row-not-shown"
done

echo "EVIDENCE-CLAIM holds"
