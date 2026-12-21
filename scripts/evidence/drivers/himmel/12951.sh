#!/usr/bin/env bash
# verify: feature
# mutate: scripts/verify/t3-wake-contract.sh:41
# evidence: the T3 wake-contract verifier passes only when all five wake rows (green checks, red checks, payload safety, delegate completion, top-level control) and the untrusted-comment boundary hold; a missing row or boundary fails it, and --live refuses the production repo by name (https://github.com/yotamleo-org/Himmel).
# not-shown: a live T3 session producing the wake observations, which need the operator's T3 install (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
verifier_dir=scripts/verify
sut="$verifier_dir/t3-wake-contract.sh"
[ -f "$sut" ] || fail "no wake-contract verifier at this ref"

echo "1. bash $sut --dry-run"
out="$(bash "$sut" --dry-run 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(green_checks|red_checks|payload_safety|delegate_completion|toplevel_control|t3-wake-contract)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the built-in contract did not pass"
[ "$(printf '%s\n' "$out" | grep -c ' PASS ')" -eq 5 ] || fail "not all five wake rows report PASS"

prod=example-org/Himmel
echo "2. bash $sut --live --repo $prod"
out="$(bash "$sut" --live --repo "$prod" --fixture-dir . 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" -ne 0 ] || fail "--live accepted the production repo"
printf '%s\n' "$out" | grep -q 'refuses the production repo' || fail "--live did not refuse the production repo by name"

echo "EVIDENCE-CLAIM holds"
