#!/usr/bin/env bash
# scripts/t3/chief-thread.sh - print the T3 thread id of an active chief registered in chief-target.json.
# Usage: chief-thread.sh [--name <chief>] [--doc <handover-doc>] [--with-doc]; neither flag keeps the one primary chief; --with-doc adds a tab and the registered doc. rc 0 id printed, 2 usage, 3 no match or several, 4 registry unreadable.
set -u
CP_DIR="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
FILE="$CP_DIR/chief-target.json"
name="" doc="" show=""
while [ "$#" -gt 0 ]; do
    if [ "$1" = --with-doc ]; then show=1; shift; continue; fi
    [ "$#" -ge 2 ] || { echo "usage: chief-thread.sh [--name <chief>] [--doc <doc>]" >&2; exit 2; }
    [ -n "$2" ] || { echo "chief-thread: an empty value for $1" >&2; exit 2; }
    case "$1" in
        --name) name="$2" ;;
        --doc) doc="$2" ;;
        *) echo "usage: chief-thread.sh [--name <chief>] [--doc <doc>]" >&2; exit 2 ;;
    esac
    shift 2
done
command -v jq >/dev/null 2>&1 || { echo "chief-thread: jq is required" >&2; exit 4; }
[ -r "$FILE" ] || { echo "chief-thread: no registry at $FILE" >&2; exit 4; }
ids="$(jq -rs --arg n "$name" --arg d "$doc" '
    if length != 1 then error("bad registry") else .[0] end | if (.chiefs | type) != "object" then error("bad registry") else
    [.chiefs | to_entries[] | select(.value.mode == "t3" and .value.state == "active" and ((.value.threadId // "") | type == "string" and . != ""))
     | select(if $n != "" then .key == $n elif $d != "" then true else (.value.primary // false) == true end)
     | "\(.value.threadId)\t\(.value.doc // "")"] | .[] end' "$FILE" 2>/dev/null)" || { echo "chief-thread: $FILE is unreadable" >&2; exit 4; }
matched=""
while IFS=$'\t' read -r thread registered; do
    [ -n "$thread" ] || continue
    if [ -n "$name" ] || [ -z "$doc" ] || [ "$registered" = "$doc" ] || [ "$registered" -ef "$doc" ]; then matched="$matched$thread${show:+$'\t'$registered}"$'\n'; fi
done <<< "$ids"
ids="${matched%$'\n'}"
case "$(printf '%s\n' "$ids" | grep -c .)" in
    1) printf '%s\n' "$ids" ;;
    0) echo "chief-thread: no active T3 chief matches" >&2; exit 3 ;;
    *) echo "chief-thread: more than one active T3 chief matches; pass --name" >&2; exit 3 ;;
esac
