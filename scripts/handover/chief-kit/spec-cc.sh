#!/usr/bin/env bash
# usage: spec-cc.sh <O-id> <keys> <spec> <spec sha256> <page|->
# Lists a signed spec for the poller's one daily message. Exit 0 listed, 1 not listed, 2 arguments, 77 refused.
set -u
export LC_ALL=C.UTF-8

[ "$#" -eq 5 ] || { echo "usage: spec-cc.sh <O-id> <keys> <spec> <spec sha256> <page|->" >&2; exit 2; }
keys="$2" spec="$3"

if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
    echo "spec-cc: refused (a test fixture with no BRIDGE_ROOT); nothing listed" >&2
    exit 77
fi

title="$(sed -n '/^# /{s/^# *//p;q;}' "$spec" 2>/dev/null | tr '\t\r' '  ' | cut -c1-200)" # swallow-ok: an unreadable spec is listed by its file name
[ -n "$title" ] || title="$(basename "$spec")"
# The daily message leaves the direct chat only if no line names salus; keep a private path's marker.
case "$spec" in *[Ss][Aa][Ll][Uu][Ss]*) title="$title [salus]" ;; esac
list="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/spec-day.tsv"
if ! { mkdir -p "$(dirname "$list")" && printf '%s\t%s\t%s\n' "$(date +%s)" "$title" "$keys" >> "$list"; }; then
    echo "spec-cc: cannot write $list; nothing listed" >&2
    exit 1
fi
