#!/usr/bin/env bash
# verify: feature
# mutate: scripts/verify/t3-wake-contract.sh::split("", have)
# evidence: The T3 wake check accepts a recorded wake that lists two failed checks, each with its URL; it still refuses a check without its URL and a second pull request number (https://github.com/yotamleo-org/Himmel).
# not-shown: a live T3 session that sends such a wake, which needs a T3 install and a pull request with two failed checks (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
verifier_dir=scripts/verify
sut="$verifier_dir/t3-wake-contract.sh"
[ -f "$sut" ] || fail "no wake check at this ref"
. scripts/lib/prim.sh || fail "no prim.sh"
fx="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$fx"' EXIT

bash "$sut" --dry-run > "$fx/table.txt" || fail "the built-in rows do not pass"
awk '$2 == "PASS" { printf "%s\tpass\tnote\n", $1 }' "$fx/table.txt" > "$fx/rows.tsv"
[ -s "$fx/rows.tsv" ] || fail "the wake check lists no rows"

wake() {
    { printf 'pr_number\t12\npr_url\thttps://example.invalid/pull/12\nt3_boundary_marker\tnone\n'; printf '%b' "$1"; } > "$fx/payload.tsv"
    out="$(bash "$sut" --dry-run --fixture-dir "$fx" 2>&1)"
    rc=$?
}
unit='check_name\tunit\ncheck_url\thttps://example.invalid/job/1\n'
lint='check_name\tlint\ncheck_url\thttps://example.invalid/job/2\n'

wake "$unit"
echo "one: a wake with one failed check, exit $rc"
[ "$rc" -eq 0 ] || fail "a wake with one failed check is refused"

wake "$unit$lint"
echo "two: a wake with two failed checks, exit $rc"
[ "$rc" -eq 0 ] || fail "a wake with two failed checks is refused"

wake "$unit"'check_name\tlint\n'
echo "half: the second check has no URL, exit $rc"
[ "$rc" -eq 1 ] || fail "a check without its URL is accepted"
printf '%s\n' "$out" | grep -q 'a check without its check_url' || fail "a check without its URL is refused for another reason"

wake "$unit$lint"'pr_number\t13\n'
echo "again: two checks and a second pull request number, exit $rc"
[ "$rc" -eq 1 ] || fail "a second pull request number is accepted"
printf '%s\n' "$out" | grep -q 'duplicate field in payload.tsv' || fail "a second pull request number is refused for another reason"

echo "EVIDENCE-CLAIM holds"
