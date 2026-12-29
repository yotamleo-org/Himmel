#!/usr/bin/env bash
# evidence: check --tests github certifies a change under scripts/jira that skips the live Jira test when the judge's signed paper at that commit names a green live run, and refuses it when the paper has no such line. Still held: check --tests boat sends shell, Node and documented jobs to Boat alone, records their results and refuses a fenced change. The judge rejects a different package's built suite and a coloured Vitest failure.
# verify: feature
# mutate: scripts/lib/tests-github.sh::then need=live; fi
# not-shown: the live Jira test itself and its log. The paper is made up and signed by the suite's stand-in judge (https://github.com/yotamleo-org/Himmel)
# not-shown: a real machine and the operator's own settings. The prepublish suite supplies stand-ins for the pools and a separate home (https://github.com/yotamleo-org/Himmel)
# not-shown: the fast class, proof decision, trial, busy pool and missing consent are covered by test-pr-check-prepublish-b.sh (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:-${HOME:?}}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT="$case_dir"
rc=0
bash scripts/cr/test-pr-check-offbox.sh js-logs > "$case_dir/js" 2>&1 || rc=$?
grep -E '^(PASS|FAIL) js-logs:' "$case_dir/js" | sed -E '/^FAIL/s/ \(rc=.*//'
[ "$rc" = 0 ] || fail "js-logs-exit-$rc"
grep -Fxq 'PASS js-logs: the same name in another package' "$case_dir/js" || fail other-package
grep -Fxq 'PASS js-logs: a coloured failure' "$case_dir/js" || fail coloured-failure

cat > "$case_dir/cases" <<'CASES'
    lp_change boat docs/page && UNIT=1 wb_run check --title-file "$title" --body-file "$body" --tests boat
    wb_certified && lp_no_google && rs_still && grep -Fxq "ran boat $near" "$wcert" &&
        grep -Fxq 'ran boat scripts/unit/local.test.mjs' "$wcert" && grep -Fxq 'ran boat documented-commands' "$wcert"
    wb_row "Boat takes all three jobs"
    lp_change fenced scripts/sample/one.pem && wb_run check --title-file "$title" --body-file "$body" --tests boat
    wb_refused suites "fenced path" && lp_no_google && rs_still && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat refuses a fenced path"
    exit "$wbad"
CASES
cat > "$case_dir/live" <<'CASES'
    rs_change ev1 scripts/jira/code && rs_yes ev1 "$head" "$jira" && rs_jira rs_no "$jira" "the change touches scripts/jira/"
    wb_row "Ev refused without the live run line"
    rs_change ev2 scripts/jira/code && rs_yes ev2 "$head" "$jira" &&
        sy_forge ev2 ev2 "1; END {print \"live-run: $head passed 12 red 0 sha256 $(printf '%064d' 7)\"}" &&
        rs_jira wb_check && wb_certified && grep -Fxq "ran skip $jira ruled skip, decision 2912, ev2/judge" "$wcert" && rs_still
    wb_row "Ev certified with the live run line"
    exit "$wbad"
CASES
awk -v here="$PWD" -v cases="$case_dir/cases" -v live="$case_dir/live" '
    /^root=/ {print "root=\"" here "\""; next}
    {print}
    /wb_row "LP the real client is set up/ {while ((getline line <cases) > 0) print line}
    /wb_row "RS10 the change touches scripts\/jira\// {while ((getline line <live) > 0) print line}
' scripts/cr/test-pr-check-prepublish.sh > "$case_dir/suite.sh" || fail setup-suite

rc=0
bash "$case_dir/suite.sh" --part left-out > "$case_dir/log" 2>&1 || rc=$?
grep -E '^(ok|FAIL) - Boat ' "$case_dir/log" | cut -d ':' -f 1
[ "$rc" = 0 ] || fail "boat-check-exit-$rc"
grep -Fxq 'ok - Boat takes all three jobs' "$case_dir/log" || fail missing-jobs
grep -Fxq 'ok - Boat refuses a fenced path' "$case_dir/log" || fail missing-refusal

rc=0
bash "$case_dir/suite.sh" --part c > "$case_dir/log-live" 2>&1 || rc=$?
grep -E '^(ok|FAIL) - Ev ' "$case_dir/log-live" | cut -d ':' -f 1
grep -Fxq 'ok - Ev refused without the live run line' "$case_dir/log-live" || fail no-line-not-refused
grep -Fxq 'ok - Ev certified with the live run line' "$case_dir/log-live" || fail live-run-not-counted
[ "$rc" = 0 ] || fail "live-check-exit-$rc"
echo "EVIDENCE-CLAIM holds"
