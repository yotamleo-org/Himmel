#!/usr/bin/env bash
# scripts/handover/chief-kit/ice-followups.sh - HIMMEL keys cited as follow-ups in
# the last N days of ticket comments that now live in ICE (the icebox project), so a
# parked follow-up is visible instead of silent.
# Platform guard: POSIX awk, bash 3.2+; GNU or BSD date.

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
ice-followups.sh - follow-up tickets named in recent comments that now lie in the icebox project.

usage: ice-followups.sh [<mirror dir>] [--days N]      N defaults to 14

It counts a ticket that a comment of the last N days names on a line with
follow-up, deferred or residual, and whose own comments say that it was moved to ICE.
A ticket's own comments do not count for it.
Prints ice-followups=<n>, or ice-followups=? when the mirror cannot be read, then the keys.

env:  BOARD_MIRROR  the Jira mirror when no directory is given (else the project's)
exit: 0
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh"

dir=""
days=14
while [ $# -gt 0 ]; do
    case "$1" in
        --days) shift; [ $# -eq 0 ] || { days="$1"; shift; } ;;
        *) dir="$1"; shift ;;
    esac
done
dir="${dir:-${BOARD_MIRROR:-$(jira_mirror_dir)}}"
case "$days" in '' | *[!0-9]*) days=14 ;; esac

if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
    printf 'ice-followups=?\n'
    exit 0
fi

today="${ICE_FOLLOWUPS_TODAY:-$(date +%F)}"
cutoff="$(date -d "$today -$days days" +%F 2>/dev/null || date -j -v-"$days"d -f %F "$today" +%F 2>/dev/null)"  # swallow-ok: GNU date, then BSD date; an empty cutoff prints ? below
if [ -z "$cutoff" ]; then
    printf 'ice-followups=?\n'
    exit 0
fi

set -- "$dir"/HIMMEL-*.md
[ -e "$1" ] || { printf 'ice-followups=0\n'; exit 0; }
raw="$(
    awk -v cutoff="$cutoff" '
    FNR == 1 { self = FILENAME; sub(/^.*\//, "", self); sub(/\.md$/, "", self); incm = 0; inwin = 0 }
    { sub(/\r$/, "") }
    /^## Comments[ \t]*$/ { incm = 1; next }
    !incm { next }
    /^### / {
        inwin = 0
        if (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) inwin = (substr($0, RSTART, RLENGTH) >= cutoff)
        next
    }
    /^Moved to (ICE-[0-9]+|the ICE project)/ { ice[self] = 1; next }
    inwin && tolower($0) ~ /follow[- ]?ups?|defer(red|ring)?|residuals?/ {
        s = $0
        while (match(s, /HIMMEL-[0-9]+/)) {
            k = substr(s, RSTART, RLENGTH)
            if (k != self) cited[k] = 1
            s = substr(s, RSTART + RLENGTH)
        }
    }
    END { for (k in cited) if (k in ice) print k }' "$@"
)" || { printf 'ice-followups=?\n'; exit 0; }
keys="$(printf '%s\n' "$raw" | sort -t- -k2,2n | sed '/^$/d')"

n=0
[ -z "$keys" ] || n="$(printf '%s\n' "$keys" | wc -l | tr -d ' ')"
printf 'ice-followups=%s\n' "$n"
[ -z "$keys" ] || printf '%s\n' "$keys"
exit 0
