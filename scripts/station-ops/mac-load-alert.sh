#!/usr/bin/env bash
# One line to the chief when the Mac is really overloaded: short memory, no free processor while runs wait long, or much work outside the waiting line; each at most once an hour. Run it once a minute on the station:
#   systemd-run --user --unit=himmel-mac-load --on-calendar='*:0/1' --slice=himmel.slice -- bash <himmel>/scripts/station-ops/mac-load-alert.sh <ssh name> <mac-run.py there>
set -uo pipefail
[ "$#" -eq 2 ] || { echo "usage: mac-load-alert.sh <ssh name> <mac-run.py there>" >&2; exit 2; }
line="$(ssh -n -o BatchMode=yes -o ConnectTimeout=20 -- "$1" "/usr/bin/python3 -I $2 --load")" || { echo "mac-load-alert: no answer from $1" >&2; exit 1; }
[ -n "$line" ] || exit 0
bash "$(dirname "${BASH_SOURCE[0]}")/../audits/chief-alert.sh" "$line" && exit 0
ssh -n -o BatchMode=yes -o ConnectTimeout=20 -- "$1" "/usr/bin/python3 -I $2 --load-unsaid"
echo "mac-load-alert: the chief did not get the line; it comes again at the next look" >&2
exit 1
