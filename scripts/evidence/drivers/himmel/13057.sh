#!/usr/bin/env bash
# evidence: the unused event rules table is gone, and retiring an armed station stops the leftover poller services while their unit files still exist
# not-shown: a real systemd user manager stopping a running service; the unit directory and systemctl are fixtures (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html)
# verify: fix
# mutate: scripts/station-ops/retire-units.sh::timeout -k 2 30 "$sc" --user stop "${RETIRED_SERVICES[@]}" >/dev/null 2>&1 || true  # swallow-ok: an inactive or unknown service, or no user manager, still gets its files removed
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. the unused event rules table"
[ ! -e scripts/t3/pr-transition-rules.tsv ] || fail "pr-transition-rules.tsv still exists"
echo "   none"

echo "2. bash scripts/station-ops/test-retire-units.sh"
out="$(bash scripts/station-ops/test-retire-units.sh 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^FAIL' || true
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the retire-units suite failed"
for row in \
    '1 the poller service is stopped while its unit file still exists' \
    '1 the watchdog service is stopped while its unit file still exists'; do
    printf '%s\n' "$out" | grep -qxF "ok - $row" || fail "no pass marker: $row"
done

echo "EVIDENCE-CLAIM holds"
