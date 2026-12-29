#!/usr/bin/env bash
# guard-worker-wakeup.sh — PreToolUse hook (matcher "ScheduleWakeup"): denies
# ScheduleWakeup for a chief-spawned worker. A worker launched headed
# by a chief (scripts/handover/chief-kit/headed-arm-worker.sh exports
# HIMMEL_CONSOLE_LEG=1 in the launching shell) has no reason to self-schedule a
# polling wakeup: every wake re-reads the worker's whole context just to find "not
# yet" (cost program), and a worker waits with ONE foreground blocking
# command anyway (docs/handover/worker-preface.md). Same shape as
# block-worker-askuserquestion.sh, which is the template for this file.
#
# Zero context cost when not a worker: the marker check is the first statement and
# an allow prints NOTHING (no stdout, no stderr) — an operator or chief session
# never sees this hook at all.
#
# Workflow nudge, not a security fence (scripts/hooks/CLAUDE.md "Fail-open vs
# fail-closed"): fails OPEN on anything it cannot parse (missing jq, malformed
# or empty stdin), so a hook bug never locks an operator's own session out of
# ScheduleWakeup.
#
# Bypass: unset HIMMEL_CONSOLE_LEG in the launching shell (session-sticky; a
# per-call prefix does not reach this hook process).
#
# Platform guard: plain env var + jq, no git/path work; any POSIX bash 3.2+.
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a
# structured hookSpecificOutput.permissionDecision on stdout — same
# belt-and-braces idiom as block-worker-askuserquestion.sh).
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-worker-wakeup.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

[ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || exit 0
if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
    # shellcheck source=../lib/workflow-guards.sh
    . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
    if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled worker_wakeup; then exit 0; fi
fi

command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
[ "$tool" = "ScheduleWakeup" ] || exit 0

deny_msg="worker wakeup-deny: a chief-spawned worker never self-schedules a polling wakeup — each wake re-reads your full context to find 'not yet'. Wait with ONE foreground blocking command (bash scripts/check-ci.sh <pr> --max-wait <s>, or a foreground until-loop), or report to the chief by SendMessage and end your turn."

reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason='"worker wakeup-deny: chief-spawned worker denied ScheduleWakeup"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
