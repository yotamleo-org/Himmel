#!/usr/bin/env bash
# evidence: when a test leaves a .git entry of its own below the top folder of the checkout on the test machine, or the look for one fails, or a link stands in the checkout's place, git does not measure the checkout again and no test of the run passes; a repository that the test removes again changes nothing; all over stand-ins for the machine and its user.
# verify: fix
# mutate: scripts/cr/pr-check-offbox-keeper.sh::left=$(sudo -n test ! -L "$co" && sudo -n find "$co"
# not-shown: a run on a real test machine, with a second user; the trial run of the last check on a test machine uses this program (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${HOME:?}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

cat >"$case_dir/case" <<'CASE'
case_left_behind() {
    real_places
    no_boat
    printf '_sb_probe() { return 1; }\n' >>"$WT/scripts/lib/suite-bwrap.sh"
    jobs_are ok
    write "$T/test-ok.sh" 'git init -q left.log && rm -rf left.log'
    ask google
    check "left-behind: control: a repository that the test removes changes nothing" says ok pass 0
    write "$T/test-ok.sh" 'git init -q left.log'
    ask google
    check "left-behind: a repository that the test leaves makes it red" test "$rc $(cut -f 2 "$OUT/verdicts")" = "0 red"
}
CASE
awk -v here="$PWD/scripts/cr" -v extra="$case_dir/case" '
    /^HERE=/ {print "HERE=\"" here "\""; next}
    /^STATION_CASES="/ {while ((getline line <extra) > 0) print line; sub(/"/, "\"left-behind ")}
    {print}' scripts/cr/test-pr-check-offbox.sh >"$case_dir/suite.sh" || fail setup-suite

run() {
    local rc
    suite="$(HIMMEL_TMP_ROOT="$case_dir" bash "$1" "$2" 2>&1)"
    rc=$?
    echo "$2: exit $rc"
    grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
    [ "$rc" = 0 ] || fail "$2-exit-$rc"
}
shown() { grep -qxF "PASS $1" <<<"$suite" || fail "row-not-shown"; }

run "$case_dir/suite.sh" left-behind
shown "left-behind: control: a repository that the test removes changes nothing"
shown "left-behind: a repository that the test leaves makes it red"
run scripts/cr/test-pr-check-offbox.sh left-repository
shown "left-repository: control: one that the test removes counts"
shown "left-repository: control: the checkout was measured"
for left in "a folder" "a file" "a look that fails" "a link for the checkout"; do
    shown "left-repository: $left: the test is red"
    shown "left-repository: $left: the checkout is not measured"
done

echo "EVIDENCE-CLAIM holds"
