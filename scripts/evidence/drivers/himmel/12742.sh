#!/usr/bin/env bash
# evidence: The flag registry check passes on the day after the three rollout flags used to expire, because those flags stay registered as permanent rows with no expiry date, and a permanent row is never treated as expired.
# not-shown: Live harness flag reads on a running dispatch.
# mutate: scripts/lib/flags.tsv::stacked_series
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/ci/check-flags.sh ] || fail "run this driver from the repository root"
out=$(bash scripts/ci/check-flags.sh --today 2026-12-20 2>&1); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "check-flags.sh --today 2026-12-20 exited $rc"
for name in stacked_series auto_go agy_design_profile; do
    awk -F'\t' -v n="$name" '$1 == n && $3 == "permanent" && $4 == "-" { f = 1 } END { exit f ? 0 : 1 }' scripts/lib/flags.tsv \
        || fail "$name is not a permanent row with no expiry date"
done
echo 'EVIDENCE-CLAIM holds'
