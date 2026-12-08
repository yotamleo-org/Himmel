#!/usr/bin/env bash
# launches-parallel.sh - start a wave's headed worker launchers in one call, at most --fan-out at once, then confirm them all.
# Usage: launches-parallel.sh [--fan-out N] [--confirm-secs S] <launcher>...  (one OK or FAIL line per launcher, in input order)
# Exit: 0 all OK, 1 any FAIL or a refused list, 2 usage. Admission stays in each launcher's own preflight (rc=10).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
SCRIPTS="$(cd "$SCRIPT_DIR/../.." && pwd)" || exit 2
# shellcheck source=../../lib/prim.sh
. "$SCRIPTS/lib/prim.sh" || exit 2

if [ "${1:-}" = "__item" ]; then
    out_dir="$2"; idx="$3"; launcher="$4"
    date +%s > "$out_dir/$idx.epoch"
    rc=0
    bash "$launcher" </dev/null >"$out_dir/$idx.out" 2>"$out_dir/$idx.err" || rc=$?
    echo "$rc" > "$out_dir/$idx.rc"
    exit 0
fi

usage() {
    echo "Usage: launches-parallel.sh [--fan-out N] [--confirm-secs S] <launcher>..." >&2
    exit 2
}

FAN_OUT=4
CONFIRM_SECS=""
LAUNCHERS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --fan-out)
            [ $# -ge 2 ] || usage
            FAN_OUT="$2"; shift 2 ;;
        --confirm-secs)
            [ $# -ge 2 ] || usage
            CONFIRM_SECS="$2"; shift 2 ;;
        -h|--help) usage ;;
        -*) echo "ERR launches-parallel: unknown flag: $1" >&2; usage ;;
        *) LAUNCHERS+=("$1"); shift ;;
    esac
done
case "$FAN_OUT" in ''|*[!0-9]*|0*) echo "ERR launches-parallel: --fan-out needs a positive integer" >&2; usage ;; esac
if [ -n "$CONFIRM_SECS" ]; then
    case "$CONFIRM_SECS" in *[!0-9]*|0*) echo "ERR launches-parallel: --confirm-secs needs a positive integer" >&2; usage ;; esac
fi
[ "${#LAUNCHERS[@]}" -gt 0 ] || usage

label_of() { local b; b="$(basename "$1")"; b="${b#launch-}"; echo "${b%.sh}"; }

bad=0
seen=" "
for p in "${LAUNCHERS[@]}"; do
    case "$(basename "$p")" in
        launch-*.sh) ;;
        *) echo "FAIL $p not named launch-*.sh"; bad=1; continue ;;
    esac
    if [ ! -f "$p" ] || [ ! -r "$p" ]; then
        echo "FAIL $p not a readable file"
        bad=1
        continue
    fi
    key="$(cd "$(dirname "$p")" && pwd -P)/$(basename "$p")" || key="$p"
    case "$seen" in
        *" $key "*) echo "FAIL $p listed twice"; bad=1; continue ;;
    esac
    seen="$seen$key "
done
if [ "$bad" -ne 0 ]; then
    echo "ERR launches-parallel: refused — nothing launched; fix the paths above and re-run the whole list" >&2
    exit 1
fi

WORK=$(tmpdir) || { echo "ERR launches-parallel: cannot make a temp dir" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

i=0
for p in "${LAUNCHERS[@]}"; do
    printf '%s\0%s\0' "$i" "$p"
    i=$(( i + 1 ))
done | xargs -0 -n 2 -P "$FAN_OUT" bash "$SCRIPT_DIR/launches-parallel.sh" __item "$WORK"

SECS_ARGS=()
[ -n "$CONFIRM_SECS" ] && SECS_ARGS=(--secs "$CONFIRM_SECS")

i=0
for p in "${LAUNCHERS[@]}"; do
    irc=missing
    [ -r "$WORK/$i.rc" ] && irc=$(cat "$WORK/$i.rc")
    if [ "$irc" = 0 ]; then
        fired=$(awk '/^fired sig-/ { l = $0 } END { print l }' "$WORK/$i.out")
        rest="${fired#fired sig-}"
        stem="${rest%% *}"
        case "$rest" in
            *" log="?*)
                log="${rest#* log=}"
                (
                    crc=0
                    bash "$SCRIPT_DIR/launch-confirm.sh" --since "$(cat "$WORK/$i.epoch")" ${SECS_ARGS[@]+"${SECS_ARGS[@]}"} "$stem" "$log" \
                        >"$WORK/$i.cout" 2>"$WORK/$i.cerr" || crc=$?
                    echo "$crc" > "$WORK/$i.crc"
                ) &
                ;;
        esac
    fi
    i=$(( i + 1 ))
done
wait

failed=0
i=0
for p in "${LAUNCHERS[@]}"; do
    label=$(label_of "$p")
    rc=missing
    [ -r "$WORK/$i.rc" ] && rc=$(cat "$WORK/$i.rc")
    if [ "$rc" != 0 ]; then
        reason=$(awk '/^REFUSED sig-/ { print prev; exit } { prev = $0 }' "$WORK/$i.out")
        [ -n "$reason" ] || reason="exit $rc"
        echo "FAIL $label rc=$rc $reason"
        failed=1
    elif [ ! -r "$WORK/$i.crc" ]; then
        echo "FAIL $label no fired line"
        failed=1
    else
        crc=$(cat "$WORK/$i.crc")
        confirmed=$(awk '/^LAUNCH-CONFIRMED / { l = $0 } END { print l }' "$WORK/$i.cout")
        if [ "$crc" = 0 ] && [ -n "$confirmed" ]; then
            echo "OK $label ${confirmed#LAUNCH-CONFIRMED }"
        else
            reason=$(awk '/^LAUNCH-UNCONFIRMED / { l = $0; sub(/^LAUNCH-UNCONFIRMED [^ ]+ ?/, "", l); print l; exit }' "$WORK/$i.cerr")
            [ -n "$reason" ] || reason=$(tail -n 1 "$WORK/$i.cerr")
            [ -n "$reason" ] || reason="exit $crc"
            echo "FAIL $label unconfirmed $reason"
            failed=1
        fi
    fi
    i=$(( i + 1 ))
done
exit "$failed"
