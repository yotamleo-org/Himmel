#!/usr/bin/env bash
# scripts/handover/chief-kit/proof-launch.sh - a fired proof wake launches its read-only proof worker by code.
#
# usage: proof-launch.sh --bucket <bucket> --doc <chief doc> --workers-from <fleet manifest>
#
# Started detached by chief-wait.sh (after a duty sweep with a `DUTY proof-wake` line, and every 30 minutes; the
# waiter's CHIEF_WAIT_PROOF_LAUNCH=0 turns that off). It fetches the chief doc's repo, reads proof_wake.py fired, claims
# each fired key's rows with an O_EXCL claim file, has gen-briefs.py write the proof brief (kind proof, proof_rows) and
# runs the launcher it wrote, then launch-confirm.sh. proof_launch.py holds the logic and the lifecycle of a claim
# (launched, refused, lost, refired, three attempts then a proof-launch-failed notice) and the caps
# (PROOF_LAUNCH_MAX a run, PROOF_LAUNCH_PER_HOUR an hour). Admission is headed-arm-worker.sh's own; nothing here repeats it.
# <bucket>/.proof-launch.lock is held with flock -n: a second runner exits 0.
# Exit: 0, 2 usage. Prints `DUTY-RAN proof-launch <KEY> <label> rows=<ids> rc=<rc>` for each launch it made.
# Seams (tests): PROOF_LAUNCH_STATE, PROOF_WAKE_NOW, PROOF_WAKE_GH, PROOF_WAKE_GIT, PROOF_LAUNCH_KILL_AFTER.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bucket="" doc="" manifest=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bucket) [ "$#" -ge 2 ] || exit 2; bucket="$2"; shift 2 ;;
        --doc) [ "$#" -ge 2 ] || exit 2; doc="$2"; shift 2 ;;
        --workers-from) [ "$#" -ge 2 ] || exit 2; manifest="$2"; shift 2 ;;
        *) echo "usage: proof-launch.sh --bucket <bucket> --doc <chief doc> --workers-from <fleet manifest>" >&2; exit 2 ;;
    esac
done
[ -n "$bucket" ] && [ -n "$doc" ] && [ -n "$manifest" ] || { echo "usage: proof-launch.sh --bucket <bucket> --doc <chief doc> --workers-from <fleet manifest>" >&2; exit 2; }
exec python3 "$HERE/proof_launch.py" --bucket "$bucket" --doc "$doc" --workers-from "$manifest"
