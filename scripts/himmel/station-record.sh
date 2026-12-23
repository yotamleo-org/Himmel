#!/usr/bin/env bash
# scripts/himmel/station-record.sh - the station record: the primary checkout, its origin, and which revisions may be synced.
# standalone-cli: operator — run by hand to record or check the primary checkout; sync-primary.sh reads it before it moves HEAD.
# Usage: station-record.sh set --primary <path> [--origin <url>] | show | check-rev <rev> [--approve-off-anchor <sha>]. Platform guard: POSIX bash 3.2+.
set -uo pipefail
export GIT_NO_REPLACE_OBJECTS=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"

die()   { echo "station-record: $*" >&2; exit 2; }
usage() { echo "usage: station-record.sh set --primary <path> [--origin <url>] | show | check-rev <rev> [--approve-off-anchor <full-sha>]" >&2; exit 2; }

home="${HIMMEL_RUNTIME_HOME:-${HOME:?}/.himmel/runtime}"
record="$home/station.record"
rec_get() { [ -f "$record" ] || die "no station record at $record"; awk -F= -v k="$1" '$1 == k { print substr($0, length(k) + 2); exit }' "$record"; }

[ $# -ge 1 ] || usage
cmd=$1; shift
case "$cmd" in
    set)
        primary="" origin=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --primary) [ $# -ge 2 ] || usage; primary=$2; shift 2 ;;
                --origin)  [ $# -ge 2 ] || usage; origin=$2; shift 2 ;;
                *) usage ;;
            esac
        done
        [ -n "$primary" ] || usage
        primary=$(cd -P "$primary" 2>/dev/null && pwd) || die "no such directory"
        [ "$(git -C "$primary" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || die "$primary is not a git work tree"
        have=$(git -C "$primary" remote get-url origin 2>/dev/null) || die "$primary has no origin remote"
        [ -n "$origin" ] || origin=$have
        [ "$origin" = "$have" ] || die "origin $origin is not the checkout's origin $have"
        mkdir -p "$home" || die "cannot create $home"
        printf 'primary=%s\norigin=%s\n' "$primary" "$origin" | atomic_write "$record" || die "cannot write the record"
        echo "station-record: primary $primary origin $origin"
        ;;
    show)
        [ $# -eq 0 ] || usage
        rec_get primary >/dev/null
        cat "$record"
        ;;
    check-rev)
        [ $# -ge 1 ] || usage
        rev=$1; shift
        approved=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --approve-off-anchor) [ $# -ge 2 ] || usage; approved=$2; shift 2 ;;
                *) usage ;;
            esac
        done
        primary=$(rec_get primary); origin=$(rec_get origin)
        [ -n "$primary" ] || die "the record names no primary"
        have=$(git -C "$primary" remote get-url origin 2>/dev/null) || have=""
        [ "$have" = "$origin" ] || { echo "station-record: origin is $have, the record says $origin" >&2; exit 4; }
        full=$(git -C "$primary" rev-parse --verify --quiet "$rev^{commit}") || die "unknown revision $rev"
        git -C "$primary" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null || die "no origin/main in $primary; fetch first"
        if git -C "$primary" merge-base --is-ancestor "$full" refs/remotes/origin/main; then
            echo "station-record: $full is in origin/main history"
            exit 0
        fi
        [ -n "$approved" ] && [ "$approved" = "$full" ] || { echo "station-record: off-anchor revision refused: $full is outside origin/main history; the operator must pass --approve-off-anchor $full" >&2; exit 3; }
        echo "station-record: $full is off-anchor, approved by the operator"
        ;;
    *) usage ;;
esac
