#!/usr/bin/env bash
# evidence: write-verdict.sh --tests-by-github signs into a judge's GO that GitHub may test a change to protected files; with that GO, impacted-suites.sh --check --record --tests-github takes the change's own suite as left to GitHub at exactly the judged commit and records the row; without the option in the GO, with another judge's NO, or one commit later, it refuses and says why; the writer refuses the option without a route number.
# verify: feature
# mutate: scripts/lib/tests-github.sh::does not say in its header that GitHub may test this version
# not-shown: the certificate of such a change, the suites GitHub leaves out, and a certificate written by hand, which test-pr-check-prepublish-b.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: binding the GO to its pull request and the merge check, which test-verify-judge-route-t3.sh and test-ready-check-g.sh cover (https://github.com/yotamleo-org/Himmel)
# not-shown: a judge in a real T3 thread; the thread's record and GitHub's answer about the open pull request are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14165.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT=$case_dir/tmp

home=$case_dir/himmel
repo=$case_dir/repo
suite=scripts/test-sample.sh
listed=scripts/listed/a.sh
mkdir -p "$home/scripts" "$repo/scripts/ci" "$repo/scripts/handover" "$repo/scripts/qa" "$repo/scripts/listed" || fail setup-folders
cp -R scripts/cr scripts/guardrails scripts/lib scripts/lanes scripts/handover scripts/hooks scripts/judge-dir.sh scripts/chokepoints.json "$home/scripts/" || fail setup-programs
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail setup-copies
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail setup-copies
echo '^scripts/listed/' > "$repo/scripts/ci/ci-trust-paths.txt"
echo '^scripts/none-a/' > "$repo/scripts/ci/ci-trust-paths-core.txt"
echo '^scripts/none-b/' > "$repo/scripts/ci/core-paths.txt"
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/none-c"}]}}]}' > "$repo/scripts/qa/model-registry.json"
printf '%s\tpr\tfixture\n' "$suite" > "$repo/scripts/ci/suite-tiers.tsv"
echo 'exit 0' | tee "$repo/$suite" > "$repo/$listed"
for d in "$home" "$repo"; do
    { git init -q "$d" && git -C "$d" remote add origin https://github.com/acme/himmel.git; } || fail setup-repo
done
{ git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base"; } || fail setup-commit
base=$(git -C "$repo" rev-parse HEAD) || fail setup-base
git -C "$repo" update-ref refs/remotes/origin/main "$base" || fail setup-main
echo "SUITE $suite = CI" > "$case_dir/verdicts"

change() {
    echo 'exit 0 # changed' | tee -a "$repo/$suite" >> "$repo/$listed"
    git -C "$repo" commit -qam "fix: change" && head=$(git -C "$repo" rev-parse HEAD)
}
{ git -C "$repo" checkout -qb topic && change; } || fail setup-change

echo 'read the change' > "$case_dir/evidence.md"
out=$(cd "$repo" && HIMMEL_REPO=$repo HANDOVER_DIR=$case_dir/none USER_SLUG=tuser bash "$home/scripts/handover/chief-kit/write-verdict.sh" early GO "$head" --branch topic --evidence-file "$case_dir/evidence.md" --tests-by-github 2>&1)
rc=$?
echo "a judge's GO with the option, without a route number: exit $rc"
grep -Fq -- '--tests-by-github needs --route-id' <<<"$out" || fail writer-does-not-know-the-option
[ "$rc" = 2 ] || fail "option-without-route-number-exit-$rc"

# shellcheck source=scripts/lib/signed-yes-fixture.sh
. scripts/lib/signed-yes-fixture.sh || fail setup-judge
{ sy_setup "$home" "$repo" && sy_author; } || fail setup-judge

ask() {
    out=$(sy_x bash "$home/scripts/cr/impacted-suites.sh" --check "$base..HEAD" --from-file "$case_dir/verdicts" --tests-github --record --branch topic --head "$head" 2>&1)
    rc=$?
    rows=$(jq -s --arg h "$head" 'map(select(.kind == "impacted" and .head == $h and .unverdicted_n == 0)) | length' "$repo/.git/cr-critic-scores.jsonl") || fail setup-rows
}
refused() {
    ask
    echo "$1: exit $rc, rows recorded $rows"
    [ "$rc" = 2 ] || fail "$2-not-refused-exit-$rc"
    grep -Fq "$listed" <<<"$out" || fail "$2-file-not-named"
    grep -Fq "$3" <<<"$out" || fail "$2-reason-not-named"
    [ "$rows" = "${4:-0}" ] || fail "$2-row-recorded"
}

sy_sign plain GO "$head" topic - || fail setup-plain-go
refused "a protected file with a judge's plain GO" plain-go "does not say in its header"
SY_OPTION=--tests-by-github sy_sign yes GO "$head" topic - || fail go-with-the-option-not-written
grep -Fxq 'tests-by-github: yes' "$(sy_file yes)" || fail line-not-signed
ask
echo "the same with a judge's GO that says it: exit $rc, rows recorded $rows"
[ "$rc" = 0 ] || fail "signed-yes-not-taken-exit-$rc"
grep -Fq '1 impacted, 0 without a verdict, 1 to CI' <<<"$out" || fail suite-not-counted
[ "$rows" = 1 ] || fail row-not-recorded
sy_sign no NO-GO "$head" topic - || fail setup-no
refused "the same with another judge's NO beside it" veto "says NO to this version" 1
sy_drop no
change || fail setup-next-commit
refused "one commit later" next-commit "no judge's signed GO names this version"

echo "EVIDENCE-CLAIM holds"
