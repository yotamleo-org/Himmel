#!/usr/bin/env bash
# evidence: One scratch pull request walks the whole ship chain on real scripts and a stubbed gh: a conventional commit with its trailers, a CR ledger row, a signed judge verdict, ready-check.sh, go.sh and merge-on-green.sh merge it pinned to the certified head, while a missing CR row, a missing or NO-GO or tampered verdict, a head that moved and a self-deferral body each stop the chain with their own exit code and no merge call.
# verify: feature
# not-shown: the live GitHub merge API and a real Jira transition, which need the operator's own login (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/handover/test-workflow-chain-e2e.sh ] || fail "no chain suite at this ref"

export HIMMEL_TMP_ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
echo "1. bash scripts/handover/test-workflow-chain-e2e.sh"
out="$(bash scripts/handover/test-workflow-chain-e2e.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(-- |FAIL|workflow chain e2e:|== workflow chain e2e passed)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the chain suite failed"
printf '%s\n' "$out" | grep -q '^ok - happy: merge-on-green.sh merges over go.sh' || fail "the happy path did not merge"
for gate in a b c d e; do
    printf '%s\n' "$out" | grep -q "^ok - $gate: " || fail "stop-gate $gate printed no passing row"
done
printf '%s\n' "$out" | grep -q ' 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
