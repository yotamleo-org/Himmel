#!/usr/bin/env bash
# block-worker-askuserquestion.sh — PreToolUse hook (matcher "AskUserQuestion"):
# denies a question window (AskUserQuestion, and Codex's request_user_input and
# request_user_input_async) for a chief-spawned worker and for a T3 child thread. A worker
# launched headed by a chief (scripts/handover/chief-kit/headed-arm-worker.sh,
# exports HIMMEL_CONSOLE_LEG=1 in the launching shell) runs in a
# window nobody answers: two workers parked on an AskUserQuestion call on
# 2026-09-10 — one 77 minutes with its diff already complete, the other
# despite an explicit NEVER in its brief. Second drift on prose -> structural
# (root CLAUDE.md "Adding a rule").
#
# Workflow nudge, not a security fence (scripts/hooks/CLAUDE.md "Fail-open vs
# fail-closed"): fails OPEN on anything it cannot parse (missing jq, malformed
# or empty stdin), so a hook bug never locks an operator's own session out of
# AskUserQuestion.
#
# Bypass: unset HIMMEL_CONSOLE_LEG in the launching shell (session-sticky; a
# per-call prefix does not reach this hook process).
#
# Platform guard: env vars, jq and (child lookup) python3, no git work; any POSIX bash 3.2+.
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a
# structured hookSpecificOutput.permissionDecision on stdout — same
# belt-and-braces idiom as guard-chief-dispatch.sh).
set -uo pipefail

[ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || [ -n "${T3CODE_THREAD_ID:-}" ] || exit 0

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-worker-askuserquestion.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
case "$tool" in AskUserQuestion | request_user_input | request_user_input_async) ;; *) exit 0 ;; esac

if [ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ]; then
    deny_msg="You are a chief-spawned worker; nobody answers in this window. Ask the chief by SendMessage (your brief names it), or wait with ONE foreground blocking command / a foreground until-loop."
else
    lib="${BASH_SOURCE[0]%/*}/t3-maintainer-lib.sh"
    # shellcheck source=scripts/hooks/t3-maintainer-lib.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        echo "block-worker-askuserquestion.sh: t3-maintainer-lib.sh missing; the child-thread check did not run" >&2
        exit 0
    fi
    parent=$(t3m_child_parent "$T3CODE_THREAD_ID")
    case $? in
        0) ;;
        1) exit 0 ;;
        *) t3m_log_unknown block-worker-askuserquestion; exit 0 ;;
    esac
    deny_msg="This is a child thread: do not open a question window. Send your parent thread $parent one message with t3_thread_send (what you need, what you recommend, what goes on meanwhile), then end the turn; the answer wakes you."
fi

reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason='"block-worker-askuserquestion: question window denied"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
