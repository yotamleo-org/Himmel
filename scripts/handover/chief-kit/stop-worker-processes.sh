#!/usr/bin/env bash
# scripts/handover/chief-kit/stop-worker-processes.sh - end a worker's runaway
# scratchpad processes by one literal path.
#
# Usage:
#   stop-worker-processes.sh <scratchpad dir> [--live]
#
# <scratchpad dir> is ONE literal absolute path of the shape
#   <root>/claude-<uid>/<project>/<session>/scratchpad      (root: /tmp)
# nothing else is accepted (no relative path, no `..`, no glob, no parent dir),
# so the verb can only reach processes a worker started from its own scratchpad.
#
# DRY RUN BY DEFAULT: without --live it only lists the matching processes.
# A process matches when its command line names <scratchpad dir>/ or its working
# directory is <scratchpad dir> or below it, or when it descends from such a process,
# and the chief's own uid owns it. A signal is sent only while the process still has
# the listed start time, so a recycled pid is not signalled; without /proc, one reused
# within the same second is not told apart. Own process and ancestors never match.
# --live sends TERM, waits up to 3 seconds, then sends KILL to what is left.
#
# Prints one line per match (pid, command line cut to 120 characters) and a final
#   matched=<n> stopped=<n> killed=<n> remaining=<n>
#
# Exit codes: 0 done (or nothing matched); 1 a process survived KILL; 2 usage or
# a path that is not a scratchpad dir; 3 refused in a dispatched worker
# (HIMMEL_WORKER=1 or HIMMEL_CONSOLE_LEG=1: only a chief stops another worker's processes); 4 the processes cannot be listed (no /proc, and ps or lsof is missing or lists nothing).
set -uo pipefail

ROOT="${STOP_WORKER_PROCESSES_ROOT:-/tmp}"

usage() { echo "usage: stop-worker-processes.sh <scratchpad dir> [--live]" >&2; exit 2; }

{ [ "${HIMMEL_WORKER:-0}" = "1" ] || [ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ]; } && { echo "stop-worker-processes: refused in a dispatched worker; only a chief stops another worker's processes" >&2; exit 3; }

dir=""
live=0
for a in "$@"; do
    case $a in
        --live) live=1 ;;
        -*) usage ;;
        *) [ -z "$dir" ] || usage; dir=$a ;;
    esac
done
[ -n "$dir" ] || usage

case $dir in */../* | */.. | */./* | */. | *//* | *[\*\?\[\]]*) echo "stop-worker-processes: refused: $dir is not a plain absolute path" >&2; exit 2 ;; esac
if ! [[ $dir =~ ^${ROOT}/claude-[0-9]+/[^/]+/[^/]+/scratchpad$ ]]; then
    echo "stop-worker-processes: refused: $dir is not a worker scratchpad dir (${ROOT}/claude-<uid>/<project>/<session>/scratchpad)" >&2
    exit 2
fi

. "$(dirname "${BASH_SOURCE[0]}")/../../lib/proc-query.sh" || exit 4
if ! proc_has_procfs; then
    if ! command -v ps >/dev/null 2>&1 || ! command -v lsof >/dev/null 2>&1; then
        echo "stop-worker-processes: no /proc, and ps or lsof is missing" >&2
        exit 4
    fi
fi
phys=$dir
if [ -d "$dir" ]; then
    phys=$(cd -P "$dir" && pwd -P) || { echo "stop-worker-processes: refused: cannot resolve $dir" >&2; exit 2; }
fi

skip=" $$ "
p=$$
while p=$(proc_ppid "$p") && [ "$p" -gt 1 ] 2>/dev/null; do
    skip="$skip$p "
done

pids=""
idents=""
matched=0
pairs=""

enroll() {
    pids="$pids $1"
    idents="$idents $1:$2"
    matched=$((matched + 1))
    printf '%s\t%s\n' "$1" "$(proc_cmdline "$1" | cut -c1-120)"
}

consider() {
    local pid=$1 start=$2 cmdline=$3 cwd=$4 hit=0
    case $cmdline in *"$dir/"* | *"$phys/"*) hit=1 ;; esac
    case $cwd in "$dir" | "$dir"/* | "$phys" | "$phys"/*) hit=1 ;; esac
    [ "$hit" = 0 ] || enroll "$pid" "$start"
}

if proc_has_procfs; then
    for d in /proc/[0-9]*; do
        pid=${d#/proc/}
        case $skip in *" $pid "*) continue ;; esac
        [ -O "$d" ] || continue
        fields=$(sed 's/.*) //' "$d/stat" 2>/dev/null)  # swallow-ok: a process that exited has no stat and reads as empty
        read -ra sf <<<"$fields"
        [ -n "${sf[19]:-}" ] && [ "${sf[0]}" != Z ] || continue
        pairs="$pairs $pid:${sf[1]}:${sf[19]}"
        cmdline=$(tr '\0' ' ' <"$d/cmdline" 2>/dev/null) || continue  # swallow-ok: a process that exited mid-scan has no cmdline and is skipped
        cwd=$(readlink "$d/cwd" 2>/dev/null) || cwd=""  # swallow-ok: a process with no readable cwd matches on its command line only
        consider "$pid" "${sf[19]}" "$cmdline" "$cwd"
    done
else
    uid=$(id -u)
    table=$(LC_ALL=C TZ=UTC ps -axww -o pid=,ppid=,uid=,state=,lstart=,args=) && [ -n "$table" ] || { echo "stop-worker-processes: ps cannot list processes" >&2; exit 4; }
    raw=$(lsof -a -u "$uid" -d cwd -Fpn 2>/dev/null) && [ -n "$raw" ] || { echo "stop-worker-processes: lsof cannot list working directories" >&2; exit 4; }  # swallow-ok: a failed or empty list exits 4 on this line
    cwds=$(awk '/^p/ { pid = substr($0, 2) } /^n/ { print pid "\t" substr($0, 2) }' <<<"$raw") && [ -n "$cwds" ] || { echo "stop-worker-processes: lsof names no working directory" >&2; exit 4; }
    while read -r pid parent owner state d1 d2 d3 d4 d5 cmdline; do
        case $skip in *" $pid "*) continue ;; esac
        [ "$owner" = "$uid" ] || continue
        case $state in Z*) continue ;; esac
        cwd=$(awk -F '\t' -v p="$pid" '$1 == p { print $2; exit }' <<<"$cwds")
        start="${d1}_${d2}_${d3}_${d4}_${d5}"
        pairs="$pairs $pid:$parent:$start"
        consider "$pid" "$start" "$cmdline" "$cwd"
    done <<<"$table"
fi

grew=1
while [ "$grew" = 1 ]; do
    grew=0
    for pair in $pairs; do
        pid=${pair%%:*}
        rest=${pair#*:}
        parent=${rest%%:*}
        case " $pids " in *" $pid "*) continue ;; esac
        case " $pids " in *" $parent "*) enroll "$pid" "${rest#*:}"; grew=1 ;; esac
    done
done

ident_ok() {
    local want="" e
    for e in $idents; do
        [ "${e%%:*}" = "$1" ] && want=${e#*:}
    done
    [ -n "$want" ] && [ "$(proc_start "$1")" = "$want" ]
}

send() {
    ident_ok "$2" && kill -"$1" "$2" 2>/dev/null
}

stopped=0
killed=0
remaining=0
if [ "$live" = 1 ] && [ "$matched" -gt 0 ]; then
    for e in $idents; do send TERM "${e%%:*}"; done
    tries=0
    while [ "$tries" -lt 6 ]; do
        alive=""
        for e in $idents; do ident_ok "${e%%:*}" && alive="$alive ${e%%:*}"; done
        [ -n "$alive" ] || break
        sleep 0.5
        tries=$((tries + 1))
    done
    for e in $idents; do
        pid=${e%%:*}
        if ident_ok "$pid"; then
            send KILL "$pid"
            sleep 0.2
            if ident_ok "$pid"; then remaining=$((remaining + 1)); else killed=$((killed + 1)); fi
        else
            stopped=$((stopped + 1))
        fi
    done
fi

echo "matched=$matched stopped=$stopped killed=$killed remaining=$remaining"
[ "$remaining" = 0 ]
