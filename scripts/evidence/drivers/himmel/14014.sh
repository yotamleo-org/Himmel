#!/usr/bin/env bash
# evidence: for a change without a protected file, impacted-suites.sh --check --tests-github takes a suite the change itself touched as left to GitHub, and it refuses the option when a protected file is touched; with the setting PREPUBLISH_OFFBOX on google, pr-check-prepublish.sh check starts no proof script for a change that owes a recording and writes a v 3 certificate that says owed; a certificate without the matching line is refused; a suite kept from the test machines is not started here either, it is left to GitHub or goes to the test machine; without the setting the proof script starts as before.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::elif [ -s "$tmp/ev-required" ]; then
# not-shown: the certificate of a change whose tests GitHub runs, with its secret scan and leak scan, which the rows WB of test-pr-check-prepublish.sh cover (https://github.com/yotamleo-org/Himmel)
# not-shown: that a merge into Himmel without a GO file stops, and what the merge check takes from GitHub's run, which test-merge-on-green-b.sh and test-ready-check-g.sh cover (https://github.com/yotamleo-org/Himmel)
# not-shown: a run on a real Google machine or Boat sandbox, and the operator's own setting on this computer (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14014.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

root=$PWD
repo=$case_dir/repo
suite=scripts/test-sample.sh
mkdir -p "$repo/scripts/ci" "$repo/scripts/handover" "$repo/scripts/qa" "$repo/scripts/listed" || fail setup-repo
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail setup-copies
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail setup-copies
echo '^scripts/listed/' > "$repo/scripts/ci/ci-trust-paths.txt"
echo '^scripts/none-a/' > "$repo/scripts/ci/ci-trust-paths-core.txt"
echo '^scripts/none-b/' > "$repo/scripts/ci/core-paths.txt"
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/none-c"}]}}]}' > "$repo/scripts/qa/model-registry.json"
printf '%s\tpr\tfixture\n' "$suite" > "$repo/scripts/ci/suite-tiers.tsv"
echo 'exit 0' | tee "$repo/$suite" > "$repo/scripts/listed/a.sh"
{ git init -q "$repo" && git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base"; } || fail setup-commit
base=$(git -C "$repo" rev-parse HEAD) || fail setup-base
git -C "$repo" update-ref refs/remotes/origin/main "$base" || fail setup-main
echo "SUITE $suite = CI" > "$case_dir/verdicts"

touch_and_ask() {
    local f
    git -C "$repo" checkout -q -f "$base" || fail setup-checkout
    for f in "$@"; do echo 'exit 0 # changed' >> "$repo/$f"; done
    git -C "$repo" commit -qam "fix: change" || fail setup-change
    out=$(cd "$repo" && bash "$root/scripts/cr/impacted-suites.sh" --check "$base..HEAD" --from-file "$case_dir/verdicts" --tests-github 2>&1)
    rc=$?
}

touch_and_ask "$suite"
echo "a touched suite, no protected file: exit $rc"
[ "$rc" = 0 ] || fail "touched-suite-not-left-to-github-exit-$rc"
grep -Fq '1 impacted, 0 without a verdict, 1 to CI' <<<"$out" || fail touched-suite-not-counted
touch_and_ask "$suite" scripts/listed/a.sh
echo "the same with a protected file: exit $rc"
[ "$rc" = 2 ] || fail "protected-file-not-refused-exit-$rc"
grep -Fq 'scripts/listed/a.sh' <<<"$out" || fail protected-file-not-named

cases="evidence-owed evidence-as-today certificate-v3 station-row station-on-machine"
# shellcheck disable=SC2086
out="$(bash scripts/cr/test-pr-check-prepublish.sh $cases 2>&1)"
rc=$?
echo "the last check with the setting google: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$out" | cut -c 1-160
[ "$rc" = 0 ] || fail "last-check-cases-exit-$rc"
for name in $cases; do
    grep -Fxq "PASS $name" <<<"$out" || fail "$name-not-shown"
done

echo "EVIDENCE-CLAIM holds"
