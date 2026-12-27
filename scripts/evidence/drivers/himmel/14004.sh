#!/usr/bin/env bash
# evidence: check --tests boat sends a shell suite, a Node suite and the documented commands to Boat alone, names them on the certificate, and refuses a fenced change without running tests here.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::boat) order=boat ;; esac
# not-shown: a real machine and the operator's own settings. The prepublish suite supplies stand-ins for the pools and a separate home (https://github.com/yotamleo-org/Himmel)
# not-shown: the fast class, proof decision, trial, busy pool and missing consent are covered by test-pr-check-prepublish-b.sh (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT="$case_dir"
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
awk -v here="$PWD" -v cases="$case_dir/cases" '
    /^root=/ {print "root=\"" here "\""; next}
    {print}
    /wb_row "LP the real client is set up/ {while ((getline line <cases) > 0) print line}
' scripts/cr/test-pr-check-prepublish.sh > "$case_dir/suite.sh" || fail setup-suite

rc=0
bash "$case_dir/suite.sh" --part left-out > "$case_dir/log" 2>&1 || rc=$?
grep -E '^(ok|FAIL) - Boat ' "$case_dir/log" | cut -d ':' -f 1
[ "$rc" = 0 ] || fail "boat-check-exit-$rc"
grep -Fxq 'ok - Boat takes all three jobs' "$case_dir/log" || fail missing-jobs
grep -Fxq 'ok - Boat refuses a fenced path' "$case_dir/log" || fail missing-refusal
echo "EVIDENCE-CLAIM holds"
