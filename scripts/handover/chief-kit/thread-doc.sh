#!/usr/bin/env bash
# thread-doc.sh - puts a T3 thread's state file on record, so that the restore after a compaction can name it.
#
# Usage: bash scripts/handover/chief-kit/thread-doc.sh set --thread <own thread id> --doc <absolute path>
set -uo pipefail
LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$HERE/../../lib/prim.sh" || exit 1

die() { echo "thread-doc: $2" >&2; exit "$1"; }

[ "${1:-}" = set ] || die 2 "usage: thread-doc.sh set --thread <own thread id> --doc <absolute path>"
shift
thread="" doc=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die 2 "$1 needs a value"
    case "$1" in
        --thread) [ -z "$thread" ] || die 2 "--thread is given twice"; thread="$2" ;;
        --doc) [ -z "$doc" ] || die 2 "--doc is given twice"; doc="$2" ;;
        *) die 2 "unknown argument: $1" ;;
    esac
    shift 2
done

case "$thread" in
    ''|.*|*[!A-Za-z0-9:._%-]*) die 2 "--thread must be a T3 thread id" ;;
esac
[ "${#thread}" -le 200 ] || die 2 "--thread is longer than 200 characters"
case "$doc" in
    *[[:cntrl:]]*) die 2 "--doc holds a control character" ;;
    /*) ;;
    *) die 2 "--doc must be an absolute path" ;;
esac
[ "${#doc}" -le 4096 ] || die 2 "--doc is longer than 4096 bytes"
[ -f "$doc" ] && [ -r "$doc" ] || die 2 "--doc is not a readable file: $doc"

dir="$HOME/.himmel/state/thread-docs"
mkdir -p "$dir" || die 1 "cannot make $dir"
shopt -s nocasematch
for other in "$dir"/*; do
    other="${other##*/}"
    if [[ $other == "$thread" ]] && [ "$other" != "$thread" ]; then
        die 2 "a thread whose id differs only in upper and lower case has a record already: $other"
    fi
done
shopt -u nocasematch
printf '%s\n' "$doc" | atomic_write "$dir/$thread" || die 1 "cannot write $dir/$thread"
echo "thread-doc: $thread -> $doc"
