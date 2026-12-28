#!/usr/bin/env bash
# evidence: rulings-in-force.sh no longer carries the dead verbs kinds, workarounds and ref-key (each is refused as usage, exit 2, and the usage text does not list them), while the verbs the GO gate, keep-gate and number guard call (next-id, report, render, find) still run.
# verify: fix
# not-shown: the live ledger and the callers that consume the results (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/handover/chief-kit/rulings-in-force.sh::record|render|check|next-id|report|renumber|closed-keys|dispose)
# billed-exempt: hermetic Check 25 driver; runs the ledger script on an empty temp bucket with no model call
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit=scripts/handover/chief-kit; sut="$kit/rulings-in-force.sh"
[ -f "$sut" ] || setup_error "no $sut"

base="$(mktemp -d "$HOME/ev11698.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
mkdir -p "$base/specs/decisions" || setup_error bucket

echo "1. the dead verbs"
retired() {
    local err rc
    err="$(bash "$sut" "$@" --bucket "$base" 2>&1 >/dev/null)"
    rc=$?
    echo "   $1: exit $rc"
    [ "$rc" -eq 2 ] || fail "$1 exited $rc, not the usage exit 2"
    grep -q -F 'rulings-in-force.sh record --bucket' <<<"$err" || fail "$1 was refused without the usage text"
}
retired kinds
retired workarounds
retired ref-key a-b
usage_text="$(bash "$sut" 2>&1)"
rc=$?
[ "$rc" = 2 ] || fail "no arguments exited $rc"
grep -q -F 'rulings-in-force.sh record --bucket' <<<"$usage_text" || fail "missing usage"
if grep -q -E 'kinds|workarounds|ref-key' <<<"$usage_text"; then fail "the usage text still lists a dead verb"; fi
echo "   usage text lists none of them"

echo "2. the live verbs"
n="$(bash "$sut" next-id --bucket "$base" 2>/dev/null)"
rc=$?
[ "$rc" = 0 ] || fail "next-id exited $rc"
echo "   next-id: $n"
[ "$n" = 1 ] || fail "next-id on an empty bucket printed [$n], not 1"
bash "$sut" report --bucket "$base" >/dev/null 2>&1
rc=$?
echo "   report: exit $rc"
[ "$rc" -eq 0 ] || fail "report exited $rc"
printf '' | bash "$sut" render --bucket "$base" >/dev/null 2>&1
rc=$?
echo "   render: exit $rc"
[ "$rc" = 0 ] || fail "render exited $rc"
err="$(bash "$sut" find --bucket "$base" 1 2>&1 >/dev/null)"
rc=$?
echo "   find: exit $rc"
[ "$rc" -eq 1 ] || fail "find for a number nobody recorded exited $rc, not 1"
if grep -q -F 'Traceback' <<<"$err"; then fail "find crashed"; fi

echo "EVIDENCE-CLAIM holds"
