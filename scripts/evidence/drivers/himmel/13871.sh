#!/usr/bin/env bash
# evidence: himmel-secrets refuses to store when it is run with a made-up HOME and writes nothing, keeps a replaced value, and restore brings that value back
# verify: feature
# mutate: scripts/lib/himmel-secrets::_hs_die "not storing $1
# not-shown: the real store of each system, which a stand-in replaces here (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/lib/test-secrets-refusal.sh
[ -f "$suite" ] || fail "no refusal test at this ref"

out="$(bash "$suite" 2>&1)"; rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "the test is red"
for row in "PASS refused under a made-up HOME, nothing written" \
    "PASS the account's own store goes through" \
    "PASS the replaced value is kept and restore brings it back"; do
    printf '%s\n' "$out" | grep -qxF -- "$row" || fail "row missing: $row"
done

echo "EVIDENCE-CLAIM holds"
