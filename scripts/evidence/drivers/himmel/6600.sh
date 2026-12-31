#!/usr/bin/env bash
# evidence: When CI on main ends red at its first attempt, main-sweep-red.yml re-runs the failed jobs once; a red second attempt is not repeated, and neither is a run that already has one when the report is run again.
# verify: feature
# mutate: scripts/ci/main-sweep-red-issue.sh:: or .event == \"push\"
# not-shown: a real repeat on GitHub, and whether its end starts the workflow again (https://docs.github.com/actions); the condition and the step are read from the workflow and run here with a stand-in for gh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v node >/dev/null 2>&1 || fail "no node"
suite=scripts/ci/test-main-sweep-red-workflow.sh
[ -f .github/workflows/main-sweep-red.yml ] || fail "no reporter workflow at this ref"
: "${TMPDIR:?}"
. scripts/lib/prim.sh || fail "no prim.sh at this ref"
t="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$t"' EXIT

awk '$0 == "  rerun-once:" { f = 1; next } f && /^ ? ?[^ ]/ { f = 0 } f' .github/workflows/main-sweep-red.yml > "$t/job"
[ -s "$t/job" ] || fail "no job repeats a red run of main"
awk '/^    if: >-$/ { f = 1; next } f && /^ ? ? ? ?[^ ]/ { f = 0 } f' "$t/job" > "$t/condition"
awk '/^        run: [|]$/ { f = 1; next } f { sub(/^          /, ""); print }' "$t/job" > "$t/step.sh"
[ -s "$t/condition" ] || fail "the job has no condition to read"
[ -s "$t/step.sh" ] || fail "the job has no step to read"

cat > "$t/condition.js" <<'JS'
const [file, event, conclusion, attempt] = process.argv.slice(2);
const text = require('fs').readFileSync(file, 'utf8').trim();
const github = { event: { workflow_run: { event, conclusion, run_attempt: Number(attempt) } } };
console.log(new Function('github', 'cancelled', `return (${text});`)(github, () => false) ? 'starts' : 'skipped');
JS

mkdir "$t/bin" || fail "no scratch folder"
cat > "$t/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
    "api repos/o/r/actions/runs/4711 --jq .run_attempt") echo "$PRESENT" ;;
    "api repos/o/r/actions/runs/4711 --jq .conclusion") echo failure ;;
    "api --paginate repos/o/r/actions/runs/4711/jobs --jq "*) [ "$NAMES" = readable ] || exit 1; echo "- lint (failure)" ;;
    "run rerun 4711 --failed --repo o/r") echo repeated >> "$CALLS" ;;
    *) echo "unexpected: gh $*" >&2; exit 9 ;;
esac
GH
chmod +x "$t/bin/gh" || fail "no stand-in for gh"

bad=""
row() {
    local label="$1" conclusion="$2" attempt="$3" present="$4" names="$5" want="$6" job got
    : > "$t/calls"; : > "$t/summary"
    job="$(node "$t/condition.js" "$t/condition" "${7:-push}" "$conclusion" "$attempt")" || fail "the condition cannot be read"
    got="job $job"
    if [ "$job" = starts ]; then
        PATH="$t/bin:$PATH" PRESENT="$present" NAMES="$names" CALLS="$t/calls" GITHUB_REPOSITORY=o/r RUN_ID=4711 \
            GITHUB_STEP_SUMMARY="$t/summary" bash -e "$t/step.sh" > "$t/log" 2>&1 || got="$got, step failed"
        got="$got, repeats $(grep -c repeated "$t/calls")"
        [ ! -s "$t/summary" ] || got="$got, summary ends '$(tail -n 1 "$t/summary")'"
    fi
    echo "$label: $got"
    [ "$got" = "$want" ] || { bad="$bad [$label]"; echo "   expected: $want"; }
}
row "first attempt red" failure 1 1 readable "job starts, repeats 1, summary ends '- lint (failure)'"
row "pull request" failure 1 1 readable "job skipped" pull_request
row "scheduled timeout" timed_out 1 1 readable "job starts, repeats 1, summary ends '- lint (failure)'" schedule
row "first attempt red, job names unreadable" failure 1 1 unreadable "job starts, repeats 1, summary ends '- job names unreadable'"
row "second attempt red" failure 2 2 readable "job skipped"
row "report run again after the repeat" failure 1 2 readable "job starts, repeats 0"
row "first attempt green" success 1 1 readable "job skipped"
[ -z "$bad" ] || fail "not as claimed:$bad"

bash "$suite" > "$t/suite" 2>&1 || fail "the suite of the workflow does not pass"
for name in "no attempt condition" "present number not asked"; do
    grep -Fx "ok - W6 $name: caught by its own row alone" "$t/suite" || fail "the suite does not catch a workflow with this fault: $name"
done
bash scripts/ci/test-main-sweep-red-issue.sh > "$t/issues" 2>&1 || fail "reporter cases failed"
grep -Fx "ok - a newer green push run supersedes an older red run" "$t/issues" || fail "stale red after a newer green push"
echo "EVIDENCE-CLAIM holds"
