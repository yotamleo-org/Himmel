#!/usr/bin/env bash
# Heavy work of one kind takes turns on a computer: api 5 at a time, scan 1 at a time.
# Run: turns.sh api|scan -- <command...> (a scan also runs at the lowest priority) | Source: turn_take <kind>, held on fd 7 until the process ends.
# The place is a kernel lock, so it is free again when its holder ends, also by a kill. Exit 2: usage or no place can be made; the command did not run.

# shellcheck source=flock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/flock.sh"

TURN_NOTE_S=300

turn_take() {
    local kind="$1" places i dir waited=0
    case "$kind" in
        api) places=5 ;;
        scan) places=1 ;;
        *) echo "turns: no such kind of work: $kind (api, scan)" >&2; return 2 ;;
    esac
    case " ${HIMMEL_TURN_HELD:-} " in *" $kind "*) return 0 ;; esac
    dir="${HIMMEL_TURNS_DIR:-${HOME:-}/.himmel/state/turns}"
    declare -F himmel_flock >/dev/null || { echo "turns: this computer has neither flock nor perl, so $kind work cannot take turns" >&2; return 2; }
    mkdir -p "$dir" 2>/dev/null || { echo "turns: cannot create $dir" >&2; return 2; }
    while :; do
        for ((i = 1; i <= places; i++)); do
            { exec 7>>"$dir/$kind-$i"; } 2>/dev/null || { echo "turns: cannot open $dir/$kind-$i" >&2; return 2; }
            if himmel_flock -n 7; then # prim-ok: tried without waiting, one file per place, held until the process ends
                export HIMMEL_TURN_HELD="${HIMMEL_TURN_HELD:+$HIMMEL_TURN_HELD }$kind"
                return 0
            fi
        done
        exec 7>&-
        [ $((waited % TURN_NOTE_S)) -ne 0 ] || echo "turns: all $places places for $kind work on this computer are taken; waiting (${waited}s so far)" >&2
        sleep 1
        waited=$((waited + 1))
    done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    [ "$#" -ge 3 ] && [ "$2" = -- ] || { echo "usage: turns.sh api|scan -- <command...>" >&2; exit 2; }
    kind="$1"
    shift 2
    turn_take "$kind" || exit 2
    if [ "$kind" = scan ]; then
        renice -n 19 -p "$$" >/dev/null
        ! command -v ionice >/dev/null || ionice -c 3 -p "$$"
    fi
    exec "$@"
fi
