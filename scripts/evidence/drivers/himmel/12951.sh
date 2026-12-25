#!/usr/bin/env bash
# verify: feature
# mutate: scripts/verify/t3-wake-contract.sh::*/himmel|*/himmel.git) die "--live refuses the production repo $repo; use a disposable project" ;;
# evidence: the T3 wake-contract verifier passes only when all five wake rows (green checks, red checks, payload safety, delegate completion, top-level control) hold and the recorded wake payload is well formed (known fields only, no T3 boundary marker); a missing row or an unexpected payload field fails it, and --live refuses the production repo by name (https://github.com/yotamleo-org/Himmel).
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

. scripts/lib/prim.sh || fail "no prim.sh"
fx="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$fx"' EXIT
tab="$(printf '\t')"
printf 'green_checks%spass%sn\nred_checks%spass%sn\npayload_safety%spass%sn\ndelegate_completion%spass%sn\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" > "$fx/rows.tsv"
printf 'pr_number%s1\npr_url%su\ncomment_author%sa\ncomment_snippet%sx\nt3_boundary_marker%snone\n' "$tab" "$tab" "$tab" "$tab" "$tab" > "$fx/payload.tsv"
echo "3. bash $sut --dry-run --fixture-dir <fixture missing toplevel_control>"
out="$(bash "$sut" --dry-run --fixture-dir "$fx" 2>&1)"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 1 ] || fail "a missing wake row was not rejected by the verifier"
printf "%s\n" "$out" | grep -q "contract row toplevel_control is missing" || fail "a missing wake row was not rejected by the verifier"
printf 'toplevel_control%spass%sn\n' "$tab" "$tab" >> "$fx/rows.tsv"
printf 'comment_body%sfull untrusted text\n' "$tab" >> "$fx/payload.tsv"
echo "4. bash $sut --dry-run --fixture-dir <fixture with an unexpected payload field>"
out="$(bash "$sut" --dry-run --fixture-dir "$fx" 2>&1)"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 1 ] || fail "a payload with an unexpected field was not rejected by the verifier"
printf "%s\n" "$out" | grep -q "unknown field comment_body" || fail "a payload with an unexpected field was not rejected by the verifier"

echo "EVIDENCE-CLAIM holds"
