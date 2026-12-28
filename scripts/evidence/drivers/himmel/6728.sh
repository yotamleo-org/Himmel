#!/usr/bin/env bash
# evidence: the nightly Jira live job is green only when the live suite passed whole or no secret is set, is red on a partial set, and refuses a pull request trigger
# verify: feature
# mutate: scripts/ci/jira-live.sh::vitest run live/jira-live.test.ts
set -u
# not-shown: a run against the real Jira (https://api.atlassian.com/ex/jira); it needs a token only the repository owner can make

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/ci/jira-live.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-6728.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

echo "1. the job with no secrets set"
env -u JIRA_BASE_URL -u JIRA_EMAIL -u JIRA_API_TOKEN GITHUB_STEP_SUMMARY="$w/summary" bash "$tree/scripts/ci/jira-live.sh" > "$w/unset" 2>&1 || { cat "$w/unset"; fail "unset-is-red"; }
cat "$w/unset"
grep -q 'jira-live: not set up' "$w/unset" || fail "unset-not-said"

echo "2. the job's rules and its run against a stand-in test runner"
rc=0
bash "$tree/scripts/ci/test-jira-live-workflow.sh" > "$w/rows" 2>&1 || rc=$?
for row in "all passed: green" "the live suite alone runs, switched on, against the test project" "a failed test: red, with the HTTP code and nothing else of the error" "a skipped suite is red" "caught: a pull_request trigger" "caught: the environment dropped"; do
    grep -qxF "ok - $row" "$w/rows" || fail "row-missing: $row"
    echo "ok - $row"
done
[ "$rc" = 0 ] || fail "workflow-test-exit-$rc"
echo "EVIDENCE-CLAIM holds"
