#!/usr/bin/env bash
# verify: fix
# evidence: on a machine at UTC the statusline's month window ends on the first day of the next month.
# mutate: scripts/statusline/bin/statusline.sh::nextym=$(date -d "$ym-01 +1 month"
# not-shown: the drawn status line and its cache, the other windows, time zones other than UTC, macOS and the newly started test files (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
src="scripts/statusline/bin/statusline.sh"
[ -f "$src" ] || fail "statusline.sh is absent."
window="$(sed -n '/^resolve_window() {$/,/^}$/p' "$src")"
[ -n "$window" ] || fail "statusline.sh has no resolve_window."
noon_utc_2026_06_24=1782302400
midnight_utc_2026_07_01=1782864000

echo "The month window is asked for on 2026-06-24 at noon, time zone UTC."
ends="$(TZ=UTC HIMMEL_STATUSLINE_NOW="$noon_utc_2026_06_24" bash -c "$window"'
resolve_window month
echo "$window_end"')" || fail "the month window could not be computed."
echo "The month window ends at second $ends; 2026-07-01 00:00 UTC is second $midnight_utc_2026_07_01."
[ "$ends" = "$midnight_utc_2026_07_01" ] || fail "the month window does not end at the start of the next month."
echo "EVIDENCE-CLAIM holds"
