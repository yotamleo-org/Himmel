#!/usr/bin/env bash
# guard-worker-milestone-message.sh — PreToolUse hook (matcher
# "SendMessage|mcp__himmel-bus__send|mcp__plugin_himmel-bus_himmel-bus__send"):
# denies a chief-spawned worker's message whose text starts with READY, MERGED,
# WRAPPED, LIVE, RESOLVED or CHECKPOINT. Those are Results bullets, and the chief's
# waiter already wakes the chief on the bullet; a message makes the chief spend a
# turn to read what it was woken for. The refusal names append-results.sh.
#
# Worker = HIMMEL_CONSOLE_LEG=1 (headed-arm-worker.sh exports it for every
# chief-spawned session). Exempt although it carries the marker: a release manager
# (HIMMEL_RELEASE_MANAGER=1, all six markers) and a judge (HIMMEL_CONSOLE_JUDGE=1,
# LIVE and WRAPPED only), the two kinds whose own preface sends those by message.
#
# The text read: SendMessage -> tool_input.message; the bus tool -> tool_input.b.
# A text that is absent or not a string passes. The Bash path (`bus send <to>
# <body-file>`) is refused by bin/bus itself, which reads the body file.
#
# Zero context cost when not a worker: the marker check is the first statement and
# an allow prints NOTHING.
#
# Workflow nudge, not a security fence (scripts/hooks/CLAUDE.md "Fail-open vs
# fail-closed"): fails OPEN on anything it cannot parse.
#
# Off switch: MILESTONE_MESSAGE_OK=1 in the launching shell (session-sticky; a
# per-call prefix does not reach this hook process).
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a structured
# hookSpecificOutput.permissionDecision on stdout, the idiom of
# guard-worker-wakeup.sh). bash 3.2-safe; env vars + jq only.
set -uo pipefail

[ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || exit 0
[ "${HIMMEL_RELEASE_MANAGER:-0}" = "1" ] && exit 0
[ "${MILESTONE_MESSAGE_OK:-0}" = "1" ] && exit 0

command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

marker=$(printf '%s' "$input" | jq -r '
  (if .tool_name == "SendMessage" then .tool_input.message
   elif .tool_name == "mcp__himmel-bus__send" or .tool_name == "mcp__plugin_himmel-bus_himmel-bus__send" then .tool_input.b
   else null end)
  | strings
  | capture("^\\s*(?<m>READY|MERGED|WRAPPED|LIVE|RESOLVED|CHECKPOINT)(?![A-Za-z0-9_-])").m // empty
' 2>/dev/null) || exit 0 # swallow-ok: a workflow nudge fails open on a jq error
[ -n "$marker" ] || exit 0

if [ "${HIMMEL_CONSOLE_JUDGE:-0}" = "1" ]; then
    case "$marker" in LIVE|WRAPPED) exit 0 ;; esac
fi

deny_msg='worker milestone-deny: READY, MERGED, WRAPPED, LIVE, RESOLVED and CHECKPOINT are Results bullets, never messages: the chief'"'"'s waiter already wakes the chief on the bullet. Write it with scripts/handover/chief-kit/append-results.sh, by the absolute himmel path your brief gives: append-results.sh <your handover doc> "<MARKER> …". FINDING, BLOCKED, MAIN-RED, ORPHAN, CONSULT and JUDGE-REQUEST still go by message.'

fallback='"worker milestone-deny: a milestone is a Results bullet, written with scripts/handover/chief-kit/append-results.sh"'
reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) || reason="$fallback" # swallow-ok: the fixed reason stands in when jq cannot encode
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
