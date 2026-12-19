#!/usr/bin/env bash
# evidence: The one evidence verifier prints its policy verdict for a touched fix driver with a verify header and no mutate header: a refusal naming the missing mutate header. Before this change no verifier carried that rule in one place, so prepublish, the rehearsal and Check 26 each answered differently.
# verify: fix
# mutate: scripts/evidence/verify.py:129
# not-shown: the recorded Before, After and mutant sides of a real driver, which need nested bubblewrap (https://github.com/containers/bubblewrap) and are proven by scripts/evidence/test-verify.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/evidence/verify.py ] || fail "no unified verifier at this ref"

echo "1. python3 -I scripts/evidence/verify.py --explain-policy --class fix --touched yes --headers verify"
out="$(python3 -I scripts/evidence/verify.py --explain-policy --class fix --touched yes --headers verify 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"

[ "$out" = "fail: touched fix driver has no # mutate:" ] || fail "the policy verdict is not the missing-mutate refusal"
echo "EVIDENCE-CLAIM holds"
