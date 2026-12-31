#!/usr/bin/env bash
# scripts/lanes/ceiling-conformance.sh - does every live claude
# session carry the --autocompact ceiling its kind requires?
# PLATFORM GUARD: Linux-only, reads real argv.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/claude-sessions.sh
. "$HERE/lib/claude-sessions.sh"

sessions_out="$(claude_sessions)"
sessions_rc=$?
if [ "$sessions_rc" -gt 1 ] && { [ "$sessions_rc" -ne 3 ] || [ -z "$sessions_out" ]; }; then
    echo "ceiling=?"
    exit 0
fi

printf '%s\n' "$sessions_out" | awk -F'\t' '
$1 ~ /^# unreadable / {
    pid = $1
    sub(/^# unreadable /, "", pid)
    degraded = degraded (degraded == "" ? "" : ",") pid
    next
}
$1 ~ /^#/ { next }
NF < 4 { next }
{
    name = $2
    if (name == "") next
    ceiling = $4
    if (ceiling == "") ceiling = "unset"

    is_chief = (name ~ /-(console|chief)$/)
    is_worker = (name ~ /-worker/) && !is_chief

    if (is_worker)          { drift = (ceiling != "auto") }
    else if (is_chief) { drift = 0 }
    else                 { drift = (ceiling == "unset") }

    print name, ceiling
    if (drift) drifted = drifted (drifted == "" ? "" : ",") name
}
END {
    if (degraded != "") {
        print "scan-degraded:" degraded
        print "ceiling=?"
    } else if (drifted == "") {
        print "ceiling=ok"
    } else {
        print "ceiling=DRIFT:" drifted
    }
}'
exit 0
