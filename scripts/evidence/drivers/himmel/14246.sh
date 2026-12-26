#!/usr/bin/env bash
# evidence: the holder-age rows of the bank preflight fleet suite pass although the suite's start time lies 60 seconds back
# not-shown: a slow GitHub runner and the other rows of the suite; only the set-up and rows (s) to (u) run
# verify: fix
# mutate: scripts/lib/test-bank-preflight-fleet.sh::s_now="$(date +%s)"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite="$PWD/scripts/lib/test-bank-preflight-fleet.sh"
[ -f "$suite" ] || fail "no fleet suite at this ref"

script="$(awk -v late='NOW="$(( $(date +%s) - 60 ))"' '
    $0 == "NOW=\"$(date +%s)\"" { print late; moved++; next }
    /^p3="\$W\/ps3"/ { head_done = 1 }
    /^sleep 120 & s_holder=\$!$/ { rows = 1; begun++ }
    !head_done || rows { print }
    rows && /^kill "\$s_holder"/ { rows = 0; ended++ }
    END { if (moved != 1 || begun != 1 || ended != 1) exit 1 }
' "$suite")" || fail "the suite no longer has the start-time line or rows (s) to (u)"

echo "1. set-up and rows (s) to (u) of the fleet suite, start time 60 s back"
out="$(bash -c "$script" "$suite" 2>&1)"
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - \([stu]\)'

printf '%s\n' "$out" | grep -q '^FAIL' && fail "a holder-age row fails when the start time lies 60 seconds back"
[ "$(printf '%s\n' "$out" | grep -cE '^ok - \([stu]\)')" -eq 4 ] || fail "rows (s) to (u) did not all run"
echo "EVIDENCE-CLAIM holds"
