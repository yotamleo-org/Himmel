#!/usr/bin/env bash
# evidence: jira slice create files a ticket slice as a Subtask under its parent with the slice:<id> label and the parent's fixVersion, refuses a slice id the parent already has and writes nothing for it, and jira slice list and jira get show the slice Sub-tasks with key, slice id and status.
# verify: feature
# mutate: scripts/jira/src/commands/slice.ts:96
# not-shown: a live Jira Cloud write; the Jira API is mocked in the suite (REST shape https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issue-search/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
cd "$ROOT/scripts/jira" || fail "no jira package"
[ -f src/commands/slice.ts ] || fail "no slice command at this ref"
[ -d node_modules ] || fail "scripts/jira has no node_modules; run npm ci there first"

echo "1. vitest run src/commands/slice.test.ts src/commands/get.test.ts"
out="$(npx --no-install vitest run src/commands/slice.test.ts src/commands/get.test.ts 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^ *(Test Files|Tests) '
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the slice suites failed"
printf '%s\n' "$out" | grep -Eq 'Tests .* passed' || fail "the suites did not report a pass"
printf '%s\n' "$out" | grep -Eq 'Tests .*failed' && fail "the suites reported a failure"
echo "EVIDENCE-CLAIM holds"
