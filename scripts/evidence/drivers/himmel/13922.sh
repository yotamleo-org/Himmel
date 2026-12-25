#!/usr/bin/env bash
# evidence: unrecorded-merges.sh, against a stubbed gh and message sender, sends one message for a merge with no recorded approval, none for a recorded one, none twice, and reports a failed read as not checked.
# verify: feature
# not-shown: a real message in the chief's thread and the arming line, both the chief's (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
t=scripts/handover/test-unrecorded-merges.sh
[ -f "$t" ] || fail "no report test at this ref"

echo "1. bash $t"
out="$(bash "$t" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the report test failed"
grep -q '^PASS: unrecorded-merges$' <<<"$out" || fail "the test did not report a pass"
echo "EVIDENCE-CLAIM holds"
