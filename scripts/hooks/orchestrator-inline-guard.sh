#!/usr/bin/env bash
# bash 3.2-compatible (no ${var,,}, no mapfile, no associative arrays).
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "orchestrator-inline-guard.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

warn() { echo "orchestrator-inline-guard: $*" >&2; }

[ "${ORCH_GUARD_DISABLE:-0}" = "1" ] && exit 0
[ "${HIMMEL_CONSOLE:-0}" = "1" ] || [ "${HIMMEL_ORCHESTRATOR_GUARD:-0}" = "1" ] || exit 0

command -v jq >/dev/null 2>&1 || { warn "jq not on PATH — allowing (fail-open, no gate)"; exit 0; }

input=$(cat 2>/dev/null || true)
[ -n "$input" ] || exit 0

agent_id=$(printf '%s' "$input" | jq -r '.agent_id // empty' 2>/dev/null || true)
agent_type=$(printf '%s' "$input" | jq -r '.agent_type // empty' 2>/dev/null || true)
is_fork=0
if [ -n "$agent_id" ]; then
    [ "$agent_type" = "fork" ] || exit 0
    is_fork=1
fi

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)
case "$tool" in
    Edit|Write|NotebookEdit) ;;
    *) exit 0 ;;
esac

session_id=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)
[ -n "$path" ] || exit 0

path=$(printf '%s' "$path" | tr '\134' '/')

case "$path" in
    */handovers/*|handovers/*) exit 0 ;;
    */docs/*|docs/*) exit 0 ;;
    */scratchpad/*|scratchpad/*) exit 0 ;;
    */.git/*) exit 0 ;;
    *ledger*|*.jsonl) exit 0 ;;
esac
case "$path" in
    */.claude/commands/*|.claude/commands/*) ;;
    *.md|*.MD) exit 0 ;;
esac

included=0
case "$path" in
    scripts/*|*/scripts/*) included=1 ;;
esac
case "$path" in
    marketplace/plugins/*/src/*|*/marketplace/plugins/*/src/*) included=1 ;;
esac
case "$path" in
    .claude/commands/*|*/.claude/commands/*) included=1 ;;
esac
[ "$included" = "1" ] || exit 0

LOG="${ORCH_GUARD_LOG:-${HOME:-}/.claude/orchestrator-inline-guard/fires.jsonl}"
LOG_DIR=$(dirname "$LOG" 2>/dev/null || true)
if [ -n "$LOG_DIR" ]; then
    mkdir -p "$LOG_DIR" 2>/dev/null || true
fi
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

fire_log() {
    jq -nc --arg ts "$now" --arg s "$session_id" --arg t "$tool" --arg p "$path" --arg d "$1" \
        '{ts:$ts,session:$s,tool:$t,path:$p,decision:$d}' >> "$LOG" 2>/dev/null || true
}

if [ "${INLINE_IMPL_OK:-0}" = "1" ]; then
    warn "INLINE_IMPL_OK=1 — allowing inline implementation by explicit session override (audited in $LOG)"
    fire_log override
    exit 0
fi

command -v git >/dev/null 2>&1 || exit 0
cwd_dir=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null || true)
[ -n "$cwd_dir" ] || cwd_dir="${CLAUDE_PROJECT_DIR:-}"
[ -n "$cwd_dir" ] || cwd_dir="$PWD"

repo_dir=""
branch=""
branch_src=""
case "$path" in
    /*|[A-Za-z]:*)
        file_dir=$(dirname "$path")
        while [ -n "$file_dir" ] && [ ! -d "$file_dir" ]; do
            file_parent=$(dirname "$file_dir")
            [ "$file_parent" = "$file_dir" ] && break
            file_dir="$file_parent"
        done
        if [ "$(git -C "$file_dir" rev-parse --is-inside-work-tree 2>/dev/null || true)" = "true" ]; then
            repo_dir="$file_dir"
            branch_src="the edited file's worktree"
            branch=$(git -C "$repo_dir" symbolic-ref -q --short HEAD 2>/dev/null || true)
        fi
        ;;
esac
if [ -z "$repo_dir" ]; then
    repo_dir="$cwd_dir"
    branch_src="the session cwd"
    branch=$(git -C "$repo_dir" symbolic-ref -q --short HEAD 2>/dev/null || true)
fi

gitpath() {
    local p
    p=$(git -C "$repo_dir" rev-parse --git-path "$1" 2>/dev/null) || return 1
    case "$p" in
        /*|[A-Za-z]:*) printf '%s\n' "$p" ;;
        *) printf '%s/%s\n' "$repo_dir" "$p" ;;
    esac
}
merge_head=$(gitpath MERGE_HEAD)
rebase_head=$(gitpath REBASE_HEAD)
rebase_merge=$(gitpath rebase-merge)
rebase_apply=$(gitpath rebase-apply)
in_merge_or_rebase=0
[ -n "$merge_head" ] && [ -e "$merge_head" ] && in_merge_or_rebase=1
[ -n "$rebase_head" ] && [ -e "$rebase_head" ] && in_merge_or_rebase=1
[ -n "$rebase_merge" ] && [ -d "$rebase_merge" ] && in_merge_or_rebase=1
[ -n "$rebase_apply" ] && [ -d "$rebase_apply" ] && in_merge_or_rebase=1
[ "$in_merge_or_rebase" = "1" ] && exit 0

if [ "$is_fork" = "1" ]; then
    fire_log deny-fork
    fork_msg="You are a fork of the chief and this is implementation — DENIED: a fork carries the chief's whole context every turn at top-tier price.

Dispatch it instead: a FRESH Sonnet or Haiku worker via the Agent tool with an explicit model (brief it fully, it inherits nothing), or edit-runner for a specified mechanical edit that ends in a machine check. See /lanes.

Deliberate override (audited): relaunch with INLINE_IMPL_OK=1 in the launching shell."
    reason=$(printf '%s' "$fork_msg" | jq -Rs . 2>/dev/null) || reason='"orchestrator-inline-guard: fork child may not implement — dispatch a fresh worker"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$fork_msg" >&2
    exit 2
fi

default_branch=$(git -C "$repo_dir" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
default_branch="${default_branch#origin/}"
is_default=0
if [ -n "$default_branch" ]; then
    [ "$branch" = "$default_branch" ] && is_default=1
else
    [ "$branch" = "main" ] && is_default=1
    [ "$branch" = "master" ] && is_default=1
fi

if [ "$is_default" = "1" ]; then
    fire_log allow-default-branch
    jq -nc --arg ctx "You are the dispatching parent; this looks like implementation. Dispatch it to a worker lane (CLAUDE.md subagent policy) — one trivial CR-fix exemption per PR already spent? (branch '$branch' resolved from $branch_src is the repo's default branch, not a PR — inline budget not tracked for this edit)" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi
case "$branch" in
    ""|HEAD)
        fire_log allow-no-branch
        jq -nc --arg ctx "You are the dispatching parent; this looks like implementation. Dispatch it to a worker lane (CLAUDE.md subagent policy) — one trivial CR-fix exemption per PR already spent? (branch unresolvable from $branch_src — inline budget not tracked for this edit)" \
            '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
        exit 0
        ;;
esac

if [ -n "${ORCH_GUARD_STATE_DIR:-}" ]; then
    state_base="$ORCH_GUARD_STATE_DIR"
else
    state_base=$(git -C "$repo_dir" rev-parse --git-common-dir 2>/dev/null || true)
    [ -n "$state_base" ] || exit 0
    case "$state_base" in
        /*|[A-Za-z]:*) ;;
        *) state_base="$repo_dir/$state_base" ;;
    esac
    state_base="$state_base/inline-impl-spent"
fi
state_key=$(printf '%s' "$branch" | sed -e 's/%/%25/g' -e 's|/|%2F|g')
state_path="$state_base/$state_key"

if [ ! -f "$state_path" ]; then
    mkdir -p "$state_base" 2>/dev/null || true
    write_ok=0
    jq -nc --arg ts "$now" --arg s "$session_id" --arg t "$tool" --arg p "$path" \
        '{ts:$ts,session:$s,tool:$t,path:$p}' > "$state_path" 2>/dev/null \
        && [ -f "$state_path" ] && write_ok=1
    if [ "$write_ok" = "1" ]; then
        fire_log exempt-allow
        first_ctx="You are the dispatching parent; this looks like implementation — recorded as the ONE per-PR inline exemption for branch '$branch' (resolved from $branch_src). The next inline implementation edit on this branch will be DENIED: dispatch it instead via the Agent tool with an explicit model tier (CLAUDE.md subagent policy — haiku/sonnet/opus/fable, see /lanes; impl routes to native Claude subagents only, not scripts/telegram/dispatch-lane.sh)"
    else
        warn "cannot record inline-exemption state ($state_path) — allowing anyway (budget not spent)"
        fire_log exempt-allow-unrecorded
        first_ctx="You are the dispatching parent; this looks like implementation — allowed, but the per-PR inline exemption could NOT be recorded (state write failed): the budget was NOT spent, so later inline edits will not be denied by this gate. Dispatching remains the sanctioned path: the Agent tool with an explicit model tier (CLAUDE.md subagent policy; impl routes to native Claude subagents only, not scripts/telegram/dispatch-lane.sh)"
    fi
    jq -nc --arg ctx "$first_ctx" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi

spent_session=$(jq -r '.session // empty' "$state_path" 2>/dev/null || true)
spent_path=$(jq -r '.path // empty' "$state_path" 2>/dev/null || true)
if [ "$spent_session" = "$session_id" ] && [ "$spent_path" = "$path" ]; then
    fire_log retry-allow
    retry_ctx="Same file, same session as the recorded per-PR inline exemption — allowed as a retry of that edit (e.g. after a tool-level failure), no new spend. A different file, or a later session, must dispatch instead via the Agent tool with an explicit model tier (CLAUDE.md subagent policy; impl routes to native Claude subagents only, not scripts/telegram/dispatch-lane.sh)"
    jq -nc --arg ctx "$retry_ctx" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi

spent_ts=$(jq -r '.ts // "earlier"' "$state_path" 2>/dev/null || true)
case "$spent_ts" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;;
    *) spent_ts="earlier" ;;
esac
deny_msg="You are the dispatching parent and this is implementation — DENIED. The ONE per-PR inline
exemption for branch '$branch' (resolved from $branch_src) is already spent (recorded $spent_ts; CLAUDE.md subagent policy:
from the second CR round on, batch the remaining findings to a worker lane in shared-branch
mode). Per PR, not per round — round counting is the drift this gate exists to stop.

Dispatch the work instead — use the Agent tool with an explicit model tier (impl
routes to native Claude subagents only, NOT scripts/telegram/dispatch-lane.sh, whose unqualified
impl dispatch exits 2 for exactly this class of work). Use edit-runner for a specified mechanical
edit that ends in a machine check; sonnet for a well-specified implementation brief (the default
implementor); haiku for bulk mechanical work; or escalate to opus/fable for a judgment call —
see /lanes for the live inventory, and brief the child fully, it inherits nothing.

A worker stuck on repeated blocking reviews is NOT licence to implement inline —
ESCALATE instead: a higher-tier model, or the Fable tier.

Deliberate override (audited): relaunch with INLINE_IMPL_OK=1 in the launching shell —
a per-call prefix does not reach this hook."
fire_log deny
reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason='"orchestrator-inline-guard: per-PR inline exemption already spent — dispatch to a worker lane"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
