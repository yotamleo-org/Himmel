#!/usr/bin/env bash
# retitle.sh — compute the himmel-canonical session name for Claude Code's
# built-in /rename, inferred from the current git branch.
#
set -uo pipefail

_validate_key() {
    local k
    k=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
    if printf '%s' "$k" | grep -qE '^[A-Z][A-Z0-9]*-[0-9]+$'; then
        printf '%s' "$k"
    fi
}

usage() {
    echo "usage: retitle.sh [TICKET-ID ...]" >&2
    echo "  Infers <TICKET> <name> from the current git branch and prints a" >&2
    echo "  ready-to-paste /rename line. Extra args are additional ticket IDs." >&2
}

extras=""
for a in "$@"; do
    k=$(_validate_key "$a")
    if [ -z "$k" ]; then
        echo "retitle: invalid ticket id: $a" >&2
        usage
        exit 1
    fi
    extras="${extras:+$extras/}$k"
done

branch="${RETITLE_BRANCH:-}"
if [ -z "$branch" ]; then
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)
fi
[ "$branch" = HEAD ] && branch=""

if [ -z "$branch" ]; then
    slug=""
else
    case "$branch" in
        */*) slug="${branch#*/}" ;;
        *)   slug="$branch" ;;
    esac
fi

rawtoken=$(printf '%s' "$slug" | grep -oiE '[A-Za-z][A-Za-z0-9]*-[0-9]+' | head -1 || true)
validkey=$(_validate_key "$rawtoken")

if [ -n "$rawtoken" ]; then
    case "$slug" in
        "$rawtoken"-*|"$rawtoken") name="${slug#"$rawtoken"}"; name="${name#-}" ;;
        *)                         name="$slug" ;;
    esac
else
    name="$slug"
fi

ticketpart="$validkey"
if [ -n "$extras" ]; then
    ticketpart="${ticketpart:+$ticketpart/}$extras"
fi

if [ -n "$ticketpart" ] && [ -n "$name" ]; then
    final="$ticketpart $name"
elif [ -n "$ticketpart" ]; then
    final="$ticketpart"
else
    final="$name"
fi

if [ -z "$final" ]; then
    echo "retitle: no usable git branch and no ticket args — nothing to infer." >&2
    echo "  Pass ticket IDs (e.g. /retitle PROJ-123) or run the built-in /rename directly." >&2
    exit 2
fi

if [ -n "$branch" ]; then
    srcdesc="branch '$branch'"
else
    srcdesc="ticket arguments"
fi

echo "retitle: inferred from $srcdesc:"
echo
echo "  /rename $final"
echo
echo "Copy the line above and run it — Claude Code's built-in /rename sets the"
echo "session display name shown in the /resume picker and on the prompt bar."
echo "To also set your terminal tab title, relaunch with the name baked in:"
# launch-profile-ok: printed hint for the operator to run themselves, not a launch from this script
# launch-guard-ok: printed hint, not an exec
echo "  claude -n \"$final\""

if [ -z "$ticketpart" ]; then
    echo "retitle: WARN no ticket inferable from $srcdesc — suggestion has a name only." >&2
    echo "  Pass ticket IDs (e.g. /retitle PROJ-123) for a ticket-anchored name." >&2
    exit 3
fi
exit 0
