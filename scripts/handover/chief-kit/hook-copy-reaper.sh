#!/usr/bin/env bash
# hook-copy-reaper.sh — find, and with --kill end, orphaned hook copies that spin a core.
# PLATFORM GUARD: procps or macOS ps.
# Exit: 0 none, 1 found, 2 usage, 3 the process table is unreadable or a kill failed.
set -uo pipefail

usage() {
    cat <<'USAGE'
usage: hook-copy-reaper.sh [--min MINUTES] [--cpu PERCENT] [--kill]
USAGE
}

min=30
cpu=50
do_kill=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --min|--cpu)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            case "$2" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac
            if [ "$1" = --min ]; then min=$((10#$2)); else cpu=$((10#$2)); fi
            shift 2 ;;
        --kill) do_kill=1; shift ;;
        -h|--help)
            usage
            cat <<'HELP'

Finds orphaned copies of hooks: a shell of yours that runs a script from a Claude scratch folder, whose
parent is gone, older than --min (30 minutes) and at or above --cpu (50 percent).
Prints one line for each copy, then hook-copies=<n>, none or `?`. It ends nothing without --kill.
--kill sends KILL to each copy and to every process below it, also those that --min and --cpu would
not match.

exit: 0 none; 1 found, also after --kill; 2 usage; 3 the processes cannot be read, or --kill failed
HELP
            exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

table=$(ps -u "$(id -u)" -o pid=,ppid=,etime=,pcpu=,comm=,args= 2>/dev/null) || {
    echo 'hook-copies=?'; exit 3
}

result=$(printf '%s\n' "$table" | awk -v min="$min" -v cpu="$cpu" '
    function secs(e,    d, n, a) {
        d = 0
        if (index(e, "-")) { d = substr(e, 1, index(e, "-") - 1); e = substr(e, index(e, "-") + 1) }
        n = split(e, a, ":")
        return d * 86400 + (n == 3 ? a[1] * 3600 + a[2] * 60 + a[3] : a[1] * 60 + a[2])
    }
    $1 ~ /^[0-9]+$/ {
        pid = $1; ppid[pid] = $2; age[pid] = secs($3); pc[pid] = $4
        comm[pid] = $5; sub(/.*\//, "", comm[pid])
        order[++n] = pid
        script[pid] = ""
        for (i = 6; i <= NF; i++)
            if ($i ~ /^\/tmp\/claude-[^\/]*\/.*\.sh$/) { script[pid] = $i; break }
        kids[$2] = kids[$2] " " pid
    }
    function tree(p,    k, m, i) {
        out = out " " p
        m = split(kids[p], k, " ")
        for (i = 1; i <= m; i++) tree(k[i])
    }
    END {
        for (j = 1; j <= n; j++) {
            p = order[j]
            if (comm[p] !~ /^(bash|sh|dash|zsh)$/ || script[p] == "") continue
            if (!(ppid[p] == 1 || comm[ppid[p]] == "systemd")) continue
            if (age[p] < min * 60 || pc[p] + 0 < cpu) continue
            printf "pid=%s age=%dm cpu=%s script=%s\n", p, age[p] / 60, pc[p], script[p]
            tree(p)
        }
        print "kill" out
    }') || { echo 'hook-copies=?'; exit 3; }

rows=$(printf '%s\n' "$result" | sed '$d')
targets=$(printf '%s\n' "$result" | sed -n '$s/^kill *//p')
if [ -z "$rows" ]; then
    echo 'hook-copies=none'
    exit 0
fi
printf '%s\n' "$rows"
echo "hook-copies=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
if [ "$do_kill" = 1 ]; then
    # shellcheck disable=SC2086  # targets is a list of pids, split on purpose
    if "${HOOK_REAPER_KILL:-kill}" -KILL $targets; then
        echo "killed=$(printf '%s' "$targets" | tr ' ' ',')"
    else
        echo "kill-failed=$(printf '%s' "$targets" | tr ' ' ',')"
        exit 3
    fi
fi
exit 1
