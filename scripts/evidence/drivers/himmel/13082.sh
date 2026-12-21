#!/usr/bin/env bash
# evidence: A required-parent remainder conflict and the required parent of a child both drop once a later applied operator removal took the child out of the version, while a child with no later removal keeps its conflict and a removal filed before a newer re-intake leaves that intake in force.
# verify: feature
# not-shown: a live release run against a real Jira project (https://vitest.dev/guide/)
# mutate: scripts/jira/src/release/release-state.ts:218
# billed-exempt: runs the local release-state suite; no model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d scripts/jira/node_modules ] || fail "no installed dependencies in scripts/jira"
cd scripts/jira || fail "no jira package"

echo "1. vitest run src/release/release-state.test.ts -t 'required parent remainder'"
out="$(npx vitest run src/release/release-state.test.ts -t 'required parent remainder' --reporter=verbose 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '(✓|×) .*(removal|conflict still fires)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the release-state suite failed"
for t in 'a later applied operator removal drops' 'with no later removal the conflict still fires' 'a removal before a newer re-intake'; do
    printf '%s\n' "$out" | grep -q "✓.*$t" || fail "not shown passing: $t"
done
echo "EVIDENCE-CLAIM holds"
