#!/usr/bin/env bash
# Usage: knockout-ci.sh [--warn] <base>..<head>
# CI entry for knockout-gate.sh. A test-only diff passes. With --warn a failed
# or over-budget gate prints a ::warning:: annotation and exits 0 (report mode).
set -uo pipefail
warn=0
if [ "${1:-}" = --warn ]; then warn=1; shift; fi
[ $# -eq 1 ] || { echo 'usage: knockout-ci.sh [--warn] <base>..<head>' >&2; exit 2; }
rc=0
timeout -k 60 "${KNOCKOUT_BUDGET:-2700}" bash "$(dirname "$0")/knockout-gate.sh" "$1" || rc=$?
case "$rc" in
    0|3) exit 0 ;;
    2) exit 2 ;;
esac
[ "$warn" -eq 1 ] || exit "$rc"
echo "::warning title=knockout gate::knockout-gate.sh exit $rc for $1 (124/137 = over budget); see the job log"
exit 0
