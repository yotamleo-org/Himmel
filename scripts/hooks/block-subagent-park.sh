#!/usr/bin/env bash
# block-subagent-park.sh — PreToolUse hook (matcher "Bash|Monitor"): denies a
# subagent (Agent-tool worker) from parking — backgrounding a Bash call or
# reaching for the Monitor tool — inside a subagent session.
#
# WHY: worker subagents park — a long run gets backgrounded
# (run_in_background:true) or the worker reaches for the Monitor tool, then
# ENDS ITS TURN "waiting for the notification", stalling until a
# human/controller notices and nudges it awake. One wasted round-trip and a
# wall-clock stall per occurrence; five occurrences in one 2026-08-26
# overnight worker, and prose in briefs reduced but never eliminated it. Per
# CLAUDE.md's "Adding a rule — pick the cheapest layer": first drift is
# signal, on the SECOND escalate to a hook, never to stronger prose — this is
# drift five.
#
# PARENTS ARE DELIBERATELY UNAFFECTED: background-by-default is the PARENT's
# standing rule, and a parent correctly acts on the completion notification —
# a worker does not, it ends its turn and stalls instead. The asymmetry is
# the design, not an oversight.
#
# THE SEAM (settled — do not re-derive): the PreToolUse payload carries
# `agent_id` ONLY when the hook fires inside a subagent (Agent-tool
# dispatched) call (code.claude.com/docs/en/hooks, "Common Input Fields":
# "Present only when the hook fires inside a subagent call."). Present =>
# subagent session; absent => main-thread/parent. This hook uses the SAME
# extraction idiom as orchestrator-inline-guard.sh's worker exemption, at the
# INVERSE polarity:
# there, `agent_id` present EXEMPTS a worker from a parent-only gate; here,
# `agent_id` present is the PRECONDITION for firing at all.
#
# WHAT IS DENIED (subagent sessions only — agent_id present):
#   1. Bash with tool_input.run_in_background == true.
#   2. The Monitor tool (any call).
# Everything else stays allowed — in particular a foreground Bash call inside
# a subagent (no run_in_background) is never touched by this hook.
#
# sleep is DELIBERATELY NOT denied: the park pathology is ENDING THE TURN
# with work outstanding; a foreground `sleep N` blocks the turn instead of
# ending it (worst case it hits the tool timeout and returns), so it cannot
# cause a park. Denying it would be speculative scope beyond this ticket.
#
# This is a WORKFLOW-shaping hook, not a security fence (scripts/hooks/
# CLAUDE.md's fail-open-vs-closed rule): it fails OPEN on anything it cannot
# evaluate (missing jq, unparseable input, an unrecognised tool). Bash
# 3.2-compatible (no ${var,,}, no mapfile, no associative arrays).
#
# Kill switch (set in the shell that LAUNCHED Claude Code; session-sticky — a
# per-call prefix does NOT reach a hook process): SUBAGENT_PARK_GUARD_DISABLE=1
set -uo pipefail

warn() { echo "block-subagent-park: $*" >&2; }

[ "${SUBAGENT_PARK_GUARD_DISABLE:-0}" = "1" ] && exit 0
asked=0
exit_if_switched_off() {
    [ "$asked" = 0 ] || return 0
    asked=1
    if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
        # shellcheck source=../lib/workflow-guards.sh
        . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
        if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled subagent_park; then exit 0; fi
    fi
}

if ! [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] || ! command -v jq >/dev/null 2>&1; then exit_if_switched_off; fi
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-subagent-park.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || { warn "jq not on PATH — allowing (fail-open, no gate)"; exit 0; }

input=$(cat 2>/dev/null || true)
[ -n "$input" ] || exit 0

if ! printf '%s' "$input" | jq -e '(.agent_id | type) == "string" and .agent_id != ""' >/dev/null 2>&1; then
    exit 0
fi

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)

deny=0
what=""
case "$tool" in
    Bash)
        if printf '%s' "$input" | jq -e '.tool_input.run_in_background == true' >/dev/null 2>&1; then
            deny=1
            what="a Bash call with run_in_background:true"
        fi
        ;;
    Monitor)
        deny=1
        what="the Monitor tool"
        ;;
    *)
        exit 0
        ;;
esac
[ "$deny" = "1" ] || exit 0
exit_if_switched_off

deny_msg="You are a subagent (worker) — $what is DENIED here.

Backgrounding a call, or reaching for Monitor, and then ending your turn to 'wait for the
notification' is how workers PARK: a human or controller has to notice and nudge you awake before
anything continues — one wasted round-trip and a wall-clock stall every time this happens.
Parents are deliberately UNAFFECTED by this gate — background-by-default is the PARENT's
standing rule, and a parent correctly acts on the completion notification when it arrives. A
worker's turn just ENDS instead, so for you backgrounding is a stall, never a convenience.

Do this instead:
  * Run it in the FOREGROUND with an explicit, generous timeout — the Bash tool accepts up to
    600000 ms (10 minutes).
  * Genuinely longer than that? Use scripts/quiet-run.sh, then do BOUNDED foreground polls or
    reads of the log path it prints — never an unbounded wait.
  * If the work is already done, just report it — do not end your turn waiting on anything.

(A short foreground sleep is fine and is not denied by this gate — it blocks your turn rather
than ending it, so it cannot cause a park.)"

reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason='"block-subagent-park: subagent backgrounding/Monitor denied — run in the foreground instead"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
