#!/usr/bin/env bash
# evidence: An openai-codex critic row runs the confined codex CLI launcher in review mode and never hermes, so /pr-check's cross-model review does not depend on the hermes gateway; a refused launch is its own class and never counts as exhaustion.
# not-shown: a live review on the station's codex login (the wrapper's own live proof is in PR 7254; the route's live call is recorded in this PR)
# mutate: scripts/cr/critic-first-pass.sh:271
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. bash scripts/cr/test-critic-first-pass.sh"
out="$(bash scripts/cr/test-critic-first-pass.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok - T[0-9]+ |FAIL|ALL PASS)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the first-pass suite failed"
printf '%s\n' "$out" | grep -q '^ok - T1 hermes is never called$' || fail "the codex-route rows are not in the suite at this ref"
echo "EVIDENCE-CLAIM holds"
