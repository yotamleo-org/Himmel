#!/usr/bin/env bash
# scripts/lanes/ceiling-conformance.sh - does every live claude
# session carry the --autocompact ceiling its kind requires?
#
# WHY. A worker that loses --autocompact 200000 silently runs the 1m window at
# ~250k context/turn (the cost audit that opened this ticket) instead of
# refusing at launch (headed-arm.sh:391 makes the worker invariant explicit;
# this script is the runtime-side check that nothing already running has
# drifted from it). A chief is exempt by design (1m/auto is
# the chief's own context tier, not a leak).
#
# PLATFORM GUARD: Linux-only, reads real argv the
# same way tick.sh does. Bash 3.2-compatible; no associative arrays or
# mapfile.
#
# Verdict rule, per live `-n <name>` claude session:
#   - a worker (the real -n name contains -worker and does not end -console or -chief) must
#     carry --autocompact 200000, or 400000 on a claude-sonnet-5 or claude-opus-5 model (a
#     profile's sonnetAutocompact or opusAutocompact), or 850000 on those models only while
#     the context defaults are off (the .context-defaults-off switch restores 850000);
#     anything else is DRIFT.
#   - a chief (-n name ends -console or -chief) is exempt -- 1m/auto is its design.
#   - anything else (an operator relaunch, any other -n name) is DRIFT if
#     its ceiling is auto or unset.
# A process with no -n token is not a tracked session and is skipped.
#
# Name/model/ceiling come from claude_sessions() (real
# /proc/<pid>/cmdline argv, NUL-delimited), never a flattened `pgrep -af`
# line -- free-text argv (a -p/--append-system-prompt value containing the
# literal substring "-n X" or "--autocompact 200000") can no longer spoof
# the detected name or ceiling.
#
# Output: one `<name> <ceiling>` line per tracked session, then a last line
# of `ceiling=ok` or `ceiling=DRIFT:<name1>,<name2>`. If any live
# session had an unreadable cmdline, an extra `scan-degraded:<pid1>,<pid2>`
# line precedes a final `ceiling=?` -- an incomplete scan cannot certify
# ok/DRIFT over the sessions it never got to read. Exit 0 in every case --
# this is a report, not a gate.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/claude-sessions.sh
. "$HERE/lib/claude-sessions.sh"

. "$HERE/lib/context-defaults.sh"
defaults_off=0
context_defaults_enabled || defaults_off=1

sessions_out="$(claude_sessions)"
sessions_rc=$?
if [ "$sessions_rc" -gt 1 ] && { [ "$sessions_rc" -ne 3 ] || [ -z "$sessions_out" ]; }; then
    echo "ceiling=?"
    exit 0
fi

printf '%s\n' "$sessions_out" | awk -F'\t' -v defaults_off="$defaults_off" '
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

    model5 = ($3 ~ /^claude-sonnet-5/ || $3 ~ /^claude-opus-5/)
    if (is_worker)          { drift = (ceiling != "200000" && !(model5 && (ceiling == "400000" || (ceiling == "850000" && defaults_off == 1)))) }
    else if (is_chief) { drift = 0 }
    else                 { drift = (ceiling == "auto" || ceiling == "unset") }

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
