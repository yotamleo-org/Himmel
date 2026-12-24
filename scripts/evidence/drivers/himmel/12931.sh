#!/usr/bin/env bash
# evidence: coderabbit-local's judge disposition asks the route verifier to accept a signed branch-scoped API judge GO for a pre-PR head by passing the branch-disposition mode through go_check_verdict_route
# not-shown: a live Gemini judge call and a live coderabbit review; the verifier's own refusals are in scripts/lib/test-verify-judge-route.sh
# mutate: scripts/cr/coderabbit-local.mjs:360
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. node --test the judge disposition row"
out="$(node --test --test-reporter=spec --test-name-pattern='asks the route verifier for the branch-scoped API judge GO' scripts/cr/coderabbit-local.test.mjs 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(✔|✖) the judge disposition'
echo "   exit $rc"
printf '%s\n' "$out" | grep -qE '^✔ the judge disposition asks the route verifier' || fail "the disposition row did not pass"
[ "$rc" -eq 0 ] || fail "the test run exited $rc"
echo "EVIDENCE-CLAIM holds"
