#!/usr/bin/env bash
# evidence: A pull request that changes a backend module under scripts/config-ui/ and ships a runnable driver is judged by the evidence verifier, not refused as unread ui-not-judged; a real UI file still is.
# verify: fix
# mutate: scripts/evidence/verify.py:1059
# not-shown: the real pull request round trip through the publish pipeline, https://github.com/yotamleo-org/Himmel/pull/7708
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/verify/test-check26.sh ] || fail "no check 26 suite at this ref"

echo "1. bash scripts/verify/test-check26.sh"
out="$(bash scripts/verify/test-check26.sh 2>&1)"
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - 26p'
printf '%s\n' "$out" | grep -q '^ok - 26p2: ' || fail "a backend config-ui module with a driver was not judged"
printf '%s\n' "$out" | grep -q '^ok - 26p: ' || fail "a real UI path is no longer unread"
echo "EVIDENCE-CLAIM holds"
