#!/usr/bin/env bash
# evidence: impacted-suites.sh --check --tests-github takes a change of a file that a registered model covers, and still refuses a protected file; with the setting PREPUBLISH_OFFBOX on boat-google, pr-check-prepublish.sh check starts no model replay on this computer for such a change, also with a fenced path; with PREPUBLISH_LEFT_OUT on boat it asks Boat for the run and the certificate names the answer, and without an answer the certificate says the run is owed; verify accepts both; without the setting the replay starts here as before; all over stand-ins for the machines and the replay.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::if [ "$trial" = 0 ]; then replay_line || return 1; fi
# not-shown: that the merge check refuses a covered change without a counted model run, which test-ready-check-g.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: a run on a real test machine and a real model replay (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14319.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

root=$PWD
repo=$case_dir/repo
suite=scripts/test-sample.sh
mkdir -p "$repo/scripts/ci" "$repo/scripts/handover" "$repo/scripts/qa" "$repo/scripts/listed" "$repo/scripts/covered" || fail setup-repo
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail setup-copies
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail setup-copies
echo '^scripts/listed/' >"$repo/scripts/ci/ci-trust-paths.txt"
echo '^scripts/none-a/' >"$repo/scripts/ci/ci-trust-paths-core.txt"
echo '^scripts/none-b/' >"$repo/scripts/ci/core-paths.txt"
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/covered/a.sh"}]},"replay":[{"cmd":["bash","scripts/test-sample.sh"]}]}]}' >"$repo/scripts/qa/model-registry.json"
printf '%s\t^scripts/covered/a\\.sh$\n' "$suite" >"$repo/scripts/ci/tree-invariant-suites.txt"
printf '%s\tpr\tfixture\n' "$suite" >"$repo/scripts/ci/suite-tiers.tsv"
echo 'exit 0' | tee "$repo/$suite" "$repo/scripts/covered/a.sh" >"$repo/scripts/listed/a.sh"
{ git init -q "$repo" && git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base"; } || fail setup-commit
base=$(git -C "$repo" rev-parse HEAD) || fail setup-base
git -C "$repo" update-ref refs/remotes/origin/main "$base" || fail setup-main
echo "SUITE $suite = CI" >"$case_dir/verdicts"

touch_and_ask() {
    local f
    git -C "$repo" checkout -q -f "$base" || fail setup-checkout
    for f in "$@"; do echo 'exit 0 # changed' >>"$repo/$f"; done
    git -C "$repo" commit -qam "fix: change" || fail setup-change
    out=$(cd "$repo" && bash "$root/scripts/cr/impacted-suites.sh" --check "$base..HEAD" --from-file "$case_dir/verdicts" --tests-github 2>&1)
    rc=$?
}

touch_and_ask scripts/covered/a.sh
echo "a covered file: exit $rc"
[ "$rc" = 0 ] || fail "covered-change-refused-exit-$rc"
grep -Fq '1 impacted, 0 without a verdict, 1 to CI' <<<"$out" || fail replayed-suite-not-counted
touch_and_ask scripts/covered/a.sh scripts/listed/a.sh
echo "the same with a protected file: exit $rc"
[ "$rc" = 2 ] || fail "protected-file-not-refused-exit-$rc"

out="$(bash scripts/cr/test-pr-check-prepublish.sh replay-owed 2>&1)"
rc=$?
echo "the last check of a covered change with each setting: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$out" | cut -c 1-160
[ "$rc" = 0 ] || fail "last-check-exit-$rc"
grep -Fxq 'PASS replay-owed' <<<"$out" || fail replay-owed-not-shown

echo "EVIDENCE-CLAIM holds"
