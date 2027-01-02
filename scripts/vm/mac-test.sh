#!/usr/bin/env bash
# mac-test.sh — runs a test on your own Mac, or on a rented one when a run has waited there for 15 minutes.
# standalone-cli: operator — started by hand for a test that needs a Mac
# Usage: mac-test.sh <ssh name> <mac-run.py there> <command on your Mac> -- <options and command of boat-pool.sh run>
set -uo pipefail

LONG_S=900
HERE="$(cd "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
[ "$#" -ge 5 ] && [[ "$1" != -* ]] && [ "$4" = -- ] || { echo "usage: mac-test.sh <ssh name> <mac-run.py there> <command on your Mac> -- <options and command of boat-pool.sh run>" >&2; exit 2; }
mac=$1 line=$2 own=$3
shift 4

longest=$(ssh -n "$mac" "/usr/bin/python3 $line --list" | awk '
    $1 == "runs" { busy[$4] }
    $1 == "waits" { waited[NR] = $2; ticket[NR] = $4 }
    END { for (i in waited) if (!(ticket[i] in busy) && waited[i] + 0 > most) most = waited[i] + 0; print most + 0 }') ||
    { echo "mac-test: the line of $mac cannot be read" >&2; exit 1; }
if [ "$longest" -ge "$LONG_S" ]; then
    echo "mac-test: a run has waited $((longest / 60)) minutes on $mac; asking for a rented Mac" >&2
    bash "$HERE/boat/boat-pool.sh" run --mac "$@"
    rc=$?
    [ "$rc" = 125 ] || exit "$rc"
fi
echo "mac-test: runs on $mac" >&2
printf -v own '%q' "$own"
exec ssh -n "$mac" "/usr/bin/python3 $line --auto $own"
