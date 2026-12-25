#!/usr/bin/env bash
# evidence: A resolved branch still pushes after main moved in an unrelated file, the head being pushed is the one judged, and a real conflict, conflict markers and a failed fetch still refuse; so does a merge test that cannot run, unless the head already contains the base tip.
# verify: fix
# mutate: scripts/hooks/check-pr-mergeable.sh::git merge-tree --write-tree "origin/$base" "$head"
# not-shown: a real push to GitHub through the installed pre-push hook, with a live pull request (https://docs.github.com/pull-requests)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/hooks/test-check-pr-mergeable.sh ] || fail "no mergeable-gate suite at this ref"

echo "1. bash scripts/hooks/test-check-pr-mergeable.sh"
out="$(bash scripts/hooks/test-check-pr-mergeable.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(TEST:|  FAIL|test summary:)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the mergeable-gate suite failed"
printf '%s\n' "$out" | grep -q 'PASS: base moved in an unrelated file -> allowed' || fail "the suite has no unrelated-move row"
printf '%s\n' "$out" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
