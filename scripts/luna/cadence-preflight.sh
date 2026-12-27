#!/usr/bin/env bash
# cadence-preflight.sh — ask the bank preflight for a cadence without losing a silent answer.
# Usage: cadence-preflight.sh <alert-worker> <log-path> <command>...
# Prints the command's last stdout line; a verdict other than PROCEED also passes the command's stderr on. On an empty one: logs the exit code and last error line to stderr, waits CADENCE_PREFLIGHT_RETRY_SECS (300), asks once more, then raises `cadence-alert.sh fail` and prints NO-ANSWER, so a caller that reads nothing knows this script itself did not run. Always exits 0.
set -u

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
worker="$1" log="$2"
shift 2
wait_secs="${CADENCE_PREFLIGHT_RETRY_SECS:-300}"
case "$wait_secs" in ''|*[!0-9]*) wait_secs=300 ;; esac
err="$(mktemp -t cadence-preflight.XXXXXX 2>/dev/null)" || err=/dev/null
[ "$err" = /dev/null ] || trap 'rm -f "$err"' EXIT

for attempt in 1 2; do
    out="$("$@" 2>"$err")"; rc=$?
    verdict="$(printf '%s\n' "$out" | tail -n 1)"
    if [ -n "$verdict" ]; then
        [ "$verdict" = PROCEED ] || grep -v '^[[:space:]]*$' "$err" >&2
        printf '%s\n' "$verdict"
        exit 0
    fi
    last="$(grep -v '^[[:space:]]*$' "$err" 2>/dev/null | tail -n 1 | LC_ALL=C tr -c '[:print:]\n' '?' | tr -d '\n' | cut -c1-200)"
    why="exit $rc, ${last:-no error text}"
    echo "cadence-preflight: empty answer (attempt $attempt of 2): $why" >&2
    [ "$attempt" = 2 ] || sleep "$wait_secs"
done
bash "$_here/cadence-alert.sh" fail "$worker" "bank preflight gave no answer twice" "$log" \
    "preflight exited with status $rc, see the local log" "run scripts/lib/usage-preflight.sh by hand and read the cadence log" >&2
echo NO-ANSWER
exit 0
