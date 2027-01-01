#!/usr/bin/env bash
# Large scans take turns on a computer: one at a time, at the lowest priority.
# Run: turns.sh scan -- <command...>. Its exit code is the command's own; 2: usage, or no place can be made, and the command did not run.
# The place is a kernel lock of this process, so it is free again when the command ends or this process is killed. What the command
# leaves running in the background does not keep it. A scan inside a scan uses the place of the outer one.
set -uo pipefail

# shellcheck source=flock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/flock.sh"

TURN_NOTE_S=300

turn_take() {
    local kind="$1" dir waited=0 rc
    case "$kind" in
        scan) ;;
        *) echo "turns: no such kind of work: $kind (scan)" >&2; return 2 ;;
    esac
    case "${HIMMEL_TURN_HELD:-}" in "$kind":*) ! kill -0 "${HIMMEL_TURN_HELD#*:}" 2>/dev/null || return 0 ;; esac
    dir="${HIMMEL_TURNS_DIR:-${HOME:-}/.himmel/state/turns}"
    declare -F himmel_flock >/dev/null || { echo "turns: this computer has neither flock nor perl, so $kind work cannot take turns" >&2; return 2; }
    mkdir -p "$dir" 2>/dev/null || { echo "turns: cannot create $dir" >&2; return 2; }
    { exec 7>>"$dir/$kind"; } 2>/dev/null || { echo "turns: cannot open $dir/$kind" >&2; return 2; }
    while :; do
        rc=0
        himmel_flock -n 7 || rc=$?
        case "$rc" in
            0) export HIMMEL_TURN_HELD="$kind:$$"; return 0 ;;
            1) ;;
            *) echo "turns: cannot lock $dir/$kind (code $rc)" >&2; return 2 ;;
        esac
        [ $((waited % TURN_NOTE_S)) -ne 0 ] || echo "turns: another $kind runs on this computer; waiting (${waited}s so far)" >&2
        sleep 1
        waited=$((waited + 1))
    done
}

[ "$#" -ge 3 ] && [ "$2" = -- ] || { echo "usage: turns.sh scan -- <command...>" >&2; exit 2; }
turn_take "$1" || exit 2
shift 2
renice -n 19 -p "$$" >/dev/null
! command -v ionice >/dev/null || ionice -c 3 -p "$$"
"$@" <&0 7>&- &
child=$!
trap 'kill "$child" 2>/dev/null' TERM INT HUP
rc=0
wait "$child" || rc=$?
while kill -0 "$child" 2>/dev/null; do
    rc=0
    wait "$child" || rc=$?
done
exit "$rc"
