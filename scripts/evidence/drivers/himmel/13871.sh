#!/usr/bin/env bash
# evidence: himmel-secrets refuses to store when it is run with a made-up HOME and writes nothing, keeps a replaced value, and restore brings that value back
# verify: feature
# mutate: scripts/lib/himmel-secrets::_hs_die "not storing $1
# not-shown: the real store of each system, which the stand-ins in these suites replace (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

need() {
    printf '%s\n' "$out" | grep -qxF -- "$1" || fail "row missing or red: $1"
    echo "   $1"
}

echo "1. bash scripts/test-real-state-guard.sh"
out="$(bash scripts/test-real-state-guard.sh 2>&1)" || fail "the suite is red"
need "PASS - KT1 a made-up HOME: the reason"
need "PASS - KT2 an unset HOME: the reason"
need "PASS - KT5 restore under a made-up HOME: the reason"

echo "2. bash scripts/lib/test-himmel-secrets.sh"
out="$(bash scripts/lib/test-himmel-secrets.sh 2>&1)" || fail "the suite is red"
need "PASS KT an overwrite is stored, the old value is kept under the second name"
need "PASS KT restore swaps the two"

echo "EVIDENCE-CLAIM holds"
