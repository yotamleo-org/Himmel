#!/usr/bin/env bash
# evidence: the offbox judge counts a Node suite built under luna-mcp/dist and a coloured Vitest total, rejects the same file name from another package and a coloured failure, and keeps the checks below for checkout changes, local failures, machine selection, ruled skips and timed jobs.
# verify: fix
# mutate: scripts/cr/pr-check-offbox.sh::sub("/tests/", "/dist/tests/", built)
# not-shown: a run on a real test machine, with a second user; the trial run of the last check on a test machine uses this program (https://github.com/yotamleo-org/Himmel)
# not-shown: the signed record that holds a judge's note, which test-write-verdict.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${HOME:?}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

cat >"$case_dir/case" <<'CASE'
case_js_verdicts() {
    local T="marketplace/plugins/luna-mcp/tests"
    jobs_are audit.test.ts
    answer_here 'body() { echo "OFFBOX-NODE ended /there/marketplace/plugins/luna-mcp/dist/tests/audit.test.js"; }'
    check "js-verdicts: built suite passes" says audit.test.ts pass 0
    answer_here 'body() { echo "OFFBOX-NODE ended /there/marketplace/plugins/other/dist/tests/audit.test.js"; }'
    check "js-verdicts: other package refused" says audit.test.ts red 125 "stopped early"
    T=scripts/t
    jobs_are good-vitest.test.ts
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[32m39 passed\033[39m (39)\n"; }'
    check "js-verdicts: coloured pass counts" says good-vitest.test.ts pass 0
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[31m1 failed\033[39m | 38 passed (39)\n"; }'
    check "js-verdicts: coloured failure refused" says good-vitest.test.ts red 125 "exit 0, but a summary line counts a failure"
}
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
case_typed_run() {
    stand_in_pools
    jobs_are ok
    ask boat
    check "typed-run: without the setting nothing is sent to Boat" asked 0 0
}
CASE
awk -v here="$PWD/scripts/cr" -v extra="$case_dir/case" '
    /^HERE=/ {print "HERE=\"" here "\""; next}
    /^STATION_CASES="/ {while ((getline line <extra) > 0) print line; sub(/"/, "\"js-verdicts left-behind typed-run ")}
    {print}' scripts/cr/test-pr-check-offbox.sh >"$case_dir/suite.sh" || fail setup-suite

names=() pids=() codes=()
start() {
    local name=$1
    shift
    HIMMEL_TMP_ROOT="$case_dir" bash "$@" >"$case_dir/$name.log" 2>&1 &
    names+=("$name") pids+=("$!")
}
run() {
    local rc=0 i
    for i in "${!names[@]}"; do
        [ "${names[$i]}" != "$1" ] || rc=${codes[$i]}
    done
    suite="$(cat "$case_dir/$1.log")"
    echo "$1: exit $rc"
    grep -E "$2" <<<"$suite" | sed -E '/^FAIL/s/(: | \()rc=.*//' | cut -c 1-160
    [ "$rc" = 0 ] || fail "$1-exit-$rc"
}
shown() { grep -qxF "$1" <<<"$suite" || fail "row-not-shown"; }

start js-verdicts "$case_dir/suite.sh" js-verdicts
start left-behind "$case_dir/suite.sh" left-behind
start typed-run "$case_dir/suite.sh" typed-run
start left-repository scripts/cr/test-pr-check-offbox.sh left-repository
start boat-and-jobs scripts/cr/test-pr-check-offbox.sh left-out-boat-only timed-jobs
start last-check scripts/cr/test-pr-check-prepublish.sh --part left-out
for pid in "${pids[@]}"; do
    wait "$pid"
    codes+=("$?")
done

run js-verdicts '^(PASS|FAIL|SKIP) '
shown "PASS js-verdicts: built suite passes"
shown "PASS js-verdicts: other package refused"
shown "PASS js-verdicts: coloured pass counts"
shown "PASS js-verdicts: coloured failure refused"
run left-behind '^(PASS|FAIL|SKIP) '
shown "PASS left-behind: control: a repository that the test removes changes nothing"
shown "PASS left-behind: a repository that the test leaves makes it red"
run left-repository '^(PASS|FAIL|SKIP) '
shown "PASS left-repository: control: one that the test removes counts"
shown "PASS left-repository: control: the checkout was measured"
for left in "a folder" "a file" "a look that fails" "a link for the checkout"; do
    shown "PASS left-repository: $left: the test is red"
    shown "PASS left-repository: $left: the checkout is not measured"
done
run typed-run '^(PASS|FAIL|SKIP) '
shown "PASS typed-run: without the setting nothing is sent to Boat"
run last-check '^(ok|FAIL) - LP'
for row in \
    "LP7 the suite passed at Boat and fails here after the certificate: verify refuses and names it" \
    "LP7 a check after that: refused and named, and nothing more is sent" \
    "LP7 the suite failed here and Boat has not run it: refused and named, and Boat is not asked" \
    "LP7 the suite fails here while Boat works, and Boat's answer is a pass: refused and named" \
    "LP7 control: a failure at Boat and then a pass at Boat: certified" \
    "LP7 a line in Boat's record that is cut off: the pass before it does not count, and verify refuses" \
    "LP4 Boat is only busy, and beside it a suite no machine runs without a judge's line: exit 1, not 75" \
    "LP6 the line is missing in the text and Boat is only busy: exit 1, not 75"; do
    shown "ok - $row"
done
run boat-and-jobs '^(PASS|FAIL|SKIP) '
shown "PASS left-out-boat-only: a typed run without the setting is refused"
shown "PASS timed-jobs: it is gone before the first test"

hop=scripts/handover/test-hop.sh
version="$(printf '%040d' 7)"
note="$case_dir/claude-$(id -u)/evidence.md"
mkdir -m 700 "${note%/*}" || fail setup-note
judges_note() {
    local said rc=0 answer
    printf 'seen\nnote: suite-skip %s: %s\n' "$hop" "$2" >"$note"
    said="$(HIMMEL_TMP_ROOT="$case_dir" bash "$PWD/scripts/handover/chief-kit/write-verdict.sh" sample GO "$version" --pr 1 --evidence-file "$note" \
        --model sample --effort high --route-id "${version:28}" --tests-by-github --suite-skip "$hop" --suite-skip no-such-test 2>&1)" || rc=$?
    case "$rc $said" in
        "2 "*"--suite-skip $hop needs a line in the evidence"*) answer="the note is refused" ;;
        "2 "*"no decision rules a skip of no-such-test;"*) answer="the note is taken" ;;
        *) answer="another answer, exit $rc" ;;
    esac
    echo "judges-note: $1: $answer"
    [ "$answer" = "$3" ] || fail judges-note
}
judges_note "the run was red" "ran at $version on boat, red, log 0123abcd" "the note is refused"
judges_note "control: the run was green" "ran at $version on boat, green, log 0123abcd" "the note is taken"
judges_note "control: the run is owed" "not run at this version, owed before the merge: a green run" "the note is taken"

echo "EVIDENCE-CLAIM holds"
