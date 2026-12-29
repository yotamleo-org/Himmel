#!/usr/bin/env bash
set -uo pipefail
warn=0
if [ "${1:-}" = --warn ]; then warn=1; shift; fi
[ $# -eq 1 ] || { echo 'usage: knockout-ci.sh [--warn] <base>..<head>' >&2; exit 2; }
rc=0
record=$(mktemp "${TMPDIR:-/tmp}/knockout-verdict.XXXXXX") || exit 1
trap 'rm -f -- "$record"' EXIT
KNOCKOUT_VERDICT_FILE="$record" timeout -k 60 "${KNOCKOUT_BUDGET:-2700}" bash "$(dirname "$0")/knockout-gate.sh" "$1" || rc=$?
tests=$(sed -n 's/^tests=//p' "$record" | tail -n 1)
verdict=$(sed -n 's/^verdict=//p' "$record" | tail -n 1)
echo "::notice title=knockout verdict::verdict=${verdict:-none} tests=${tests:-unknown} exit=$rc"
case "$rc" in
    0|3) exit 0 ;;
    2) exit 2 ;;
esac
[ "$warn" -eq 1 ] || exit "$rc"
echo "::warning title=knockout gate::knockout-gate.sh exit $rc for $1 (124/137 = over budget); see the job log"
exit 0
