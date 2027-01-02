#!/usr/bin/env bash
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-worker-milestone-message.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

[ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || exit 0
[ "${HIMMEL_RELEASE_MANAGER:-0}" = "1" ] && exit 0
[ "${MILESTONE_MESSAGE_OK:-0}" = "1" ] && exit 0

command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
printf '%s' "$input" | jq empty >/dev/null 2>&1 || exit 0

marker=$(printf '%s' "$input" | jq -r '
  (try (if .tool_name == "SendMessage" then .tool_input.message
        elif .tool_name == "mcp__himmel-bus__send" or .tool_name == "mcp__plugin_himmel-bus_himmel-bus__send" then .tool_input.b
        else null end) catch null)
  | strings
  | capture("^\\s*(?<m>READY|MERGED|WRAPPED|LIVE|RESOLVED|CHECKPOINT)(?![A-Za-z0-9_-])").m // empty
') || exit 0
[ -n "$marker" ] || exit 0

if [ "${HIMMEL_CONSOLE_JUDGE:-0}" = "1" ]; then
    case "$marker" in LIVE|WRAPPED) exit 0 ;; esac
fi

deny_msg='worker milestone-deny: READY, MERGED, WRAPPED, LIVE, RESOLVED and CHECKPOINT are Results bullets, never messages: the chief'"'"'s waiter already wakes the chief on the bullet. Write it with scripts/handover/chief-kit/append-results.sh, by the absolute himmel path your brief gives: append-results.sh <your handover doc> "<MARKER> …". FINDING, BLOCKED, MAIN-RED, ORPHAN, CONSULT and JUDGE-REQUEST still go by message.'

fallback='"worker milestone-deny: a milestone is a Results bullet, written with scripts/handover/chief-kit/append-results.sh"'
reason=$(printf '%s' "$deny_msg" | jq -Rs .) || reason="$fallback"
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
