#!/usr/bin/env bash
# verify: feature
# evidence: stop.sh stops merges for the merge script's own stop check, says by name which threads were not reached, and leaves a hand-placed hold alone.
# mutate: scripts/handover/chief-kit/stop.sh::>> "$into"
# not-shown: the live T3 server, GitHub and state folder (the suite uses stand-ins and a scratch home), and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/handover/chief-kit/stop.sh ] || fail "no stop command at this ref"

echo "1. bash scripts/handover/chief-kit/test-stop.sh"
out="$(bash scripts/handover/chief-kit/test-stop.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok   (T1 |T5 |W1 )|FAIL|passed )'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the stop suite failed"
echo "EVIDENCE-CLAIM holds"
