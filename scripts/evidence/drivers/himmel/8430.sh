#!/usr/bin/env bash
# verify: feature
# evidence: critic-context-pack.sh cites the caller of a function a diff changed, searches a dash-prefixed name as a fixed string, puts the ticket's done criteria in the pack from the intent file without calling Jira, and stays inside its caller and byte budgets.
# mutate: scripts/cr/critic-context-pack.sh::intent_src="intent-file"
# not-shown: a live Jira ticket and a real critic reading the pack, which need the operator's station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/test-critic-context-pack.sh ] || fail "no context-pack suite at this ref"

echo "1. bash scripts/cr/test-critic-context-pack.sh"
out="$(bash scripts/cr/test-critic-context-pack.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok - (two-file|intent-file|dash name|caller budget|byte budget)|FAIL|ALL PASS)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the context-pack suite failed"
printf '%s\n' "$out" | grep -q '^ALL PASS$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
