#!/usr/bin/env bash
# orchestrator-inline-guard.sh — PreToolUse hook (matcher "Edit|Write|NotebookEdit"):
# per-PR budget gate on inline implementation by an ORCHESTRATOR (chief) session
# (CLAUDE.md "Subagent policy": inline implementation on a top-tier parent is the
# anti-pattern; the one exception is one trivial CR-fix per PR).
#
# WHO IS FENCED: only an explicit orchestrator session —
# HIMMEL_CONSOLE=1 or HIMMEL_ORCHESTRATOR_GUARD=1 in the launching shell. No
# transcript or model sniffing: a standalone session is never gated. A payload
# with agent_id is exempt (fresh leaf or worker) EXCEPT a conversation fork
# (agent_type "fork"), which is denied every implementation edit: it carries the
# chief's context at top-tier price.
#
# BUDGET: the first qualifying edit per branch is allowed and recorded under
# <git-common-dir>/inline-impl-spent/<percent-encoded branch> (the branch of the
# worktree HOLDING the edited file, never the default branch). A later edit of the
# SAME path in the SAME session is a retry and is allowed; any other edit is
# DENIED (permissionDecision deny + exit 2). Every unresolvable input fails OPEN;
# a deny needs the recorded state file as positive evidence.
#
# CARVE-OUTS (never denied, never spend): merge/rebase in progress; handovers/,
# docs/, scratchpad/, .git/, *ledger*, *.jsonl, and prose .md (except under
# .claude/commands/, where .md is the implementation format). Implementation
# surface = scripts/**, marketplace/plugins/*/src/**, .claude/commands/**; test
# files are implementation.
#
# Escape hatches (launching shell; a per-call prefix does not reach a hook):
#   INLINE_IMPL_OK=1       loud, audited override (fire-log row decision:override)
#   ORCH_GUARD_DISABLE=1   silent kill switch
# Test seams: ORCH_GUARD_LOG (fire log, default ~/.claude/orchestrator-inline-guard/
# fires.jsonl), ORCH_GUARD_STATE_DIR (budget base dir).
#
# bash 3.2-compatible (no ${var,,}, no mapfile, no associative arrays).
set -uo pipefail

warn() { echo "orchestrator-inline-guard: $*" >&2; }

[ "${ORCH_GUARD_DISABLE:-0}" = "1" ] && exit 0
[ "${HIMMEL_CONSOLE:-0}" = "1" ] || [ "${HIMMEL_ORCHESTRATOR_GUARD:-0}" = "1" ] || exit 0

command -v jq >/dev/null 2>&1 || { warn "jq not on PATH — allowing (fail-open, no gate)"; exit 0; }

input=$(cat 2>/dev/null || true)
[ -n "$input" ] || exit 0

# Worker exemption — see header. `agent_id` is present ONLY
# when this hook fires inside a subagent (Agent-tool dispatched) call; a
# dispatched worker's own edits are the desired pattern, not the anti-pattern
# this guard exists to catch.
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
    *) exit 0 ;;  # matcher already scopes this; defensive for direct invocation
esac

session_id=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)
[ -n "$path" ] || exit 0

# Normalize path separators — Windows payloads carry backslashes (octal \134
# avoids shellcheck SC1003's false single-quote-escape warning on a literal
# '\\', same armored approach as guard-memory-capture.sh).
path=$(printf '%s' "$path" | tr '\134' '/')

# ---- Exclusions (docs/prose/ledger/handover/scratchpad) — checked first, always win ----
case "$path" in
    */handovers/*|handovers/*) exit 0 ;;
    */docs/*|docs/*) exit 0 ;;
    */scratchpad/*|scratchpad/*) exit 0 ;;
    */.git/*) exit 0 ;;
    *ledger*|*.jsonl) exit 0 ;;
esac
# Markdown is prose/docs everywhere EXCEPT .claude/commands/ (see header).
case "$path" in
    */.claude/commands/*|.claude/commands/*) ;;
    *.md|*.MD) exit 0 ;;
esac

# ---- Inclusion (implementation surface) — must match at least one ----
# Test files are deliberately NOT carved out: scripts/** test
# suites are implementation.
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

# ---- Fire log (counter-metric) + shared timestamp ----
LOG="${ORCH_GUARD_LOG:-${HOME:-}/.claude/orchestrator-inline-guard/fires.jsonl}"
LOG_DIR=$(dirname "$LOG" 2>/dev/null || true)
if [ -n "$LOG_DIR" ]; then
    mkdir -p "$LOG_DIR" 2>/dev/null || true
fi
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

fire_log() {  # fire_log <decision> — one jsonl row, best-effort
    jq -nc --arg ts "$now" --arg s "$session_id" --arg t "$tool" --arg p "$path" --arg d "$1" \
        '{ts:$ts,session:$s,tool:$t,path:$p,decision:$d}' >> "$LOG" 2>/dev/null || true
}

# ---- Escape hatch: loud, audited override. Checked only once
# the edit is a qualifying gate candidate, so the audit row records exactly
# the edits the gate would have acted on. An override does NOT spend the
# budget: the exemption stays for a genuine trivial CR-fix; overrides are a
# separate, explicitly audited authority.
if [ "${INLINE_IMPL_OK:-0}" = "1" ]; then
    warn "INLINE_IMPL_OK=1 — allowing inline implementation by explicit session override (audited in $LOG)"
    fire_log override
    exit 0
fi

# ---- Repo context for the per-branch budget ----
# The budget is per PR, and the PR is the branch of the worktree that HOLDS
# the edited file — NOT the session's cwd. A parent works from
# the primary checkout (on main, by design for the lane workflow) and edits
# files inside worktrees; keying on cwd charged every such edit to "main",
# whose one spend on 2026-08-16 was never un-spent, making the one-trivial-
# CR-fix-per-PR exemption structurally ZERO. So: resolve the branch from
# dirname(file_path) when that path is ABSOLUTE and inside a work tree, and
# fall back to the cwd only when it is not. Relative paths (test fixtures,
# defensive direct invocation) always take the cwd — resolving them against
# the hook's own PWD would silently name whatever repo the hook runs in.
# Everything downstream (merge/rebase carve-out, git-common-dir state base)
# anchors on the SAME dir the branch came from, so a file in another checkout
# keeps its budget there. Every git failure allows (fail-open): the budget
# denies only on positive evidence.
command -v git >/dev/null 2>&1 || exit 0
cwd_dir=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null || true)
[ -n "$cwd_dir" ] || cwd_dir="${CLAUDE_PROJECT_DIR:-}"
[ -n "$cwd_dir" ] || cwd_dir="$PWD"

repo_dir=""
branch=""
branch_src=""
# `$path` reached here ALREADY separator-normalized (tr '\134' '/' above), so
# a Windows payload is `C:/repo/file` by now and dirname sees only '/' — the
# arm below is safe on both platforms (CR r1+r2 codex-1 flagged the raw
# `C:\repo\file` form twice, reading this hunk without that earlier line).
case "$path" in
    /*|[A-Za-z]:*)
        file_dir=$(dirname "$path")
        # A Write can create a file under a directory that does not exist yet;
        # `git -C` on it fails, and the cwd fallback would then re-create the
        # very mis-keying this fixes (CR r3 codex-1). Walk up to the nearest
        # EXISTING ancestor first — inside a worktree that is still the same
        # worktree. Terminates: dirname of a root is itself.
        while [ -n "$file_dir" ] && [ ! -d "$file_dir" ]; do
            file_parent=$(dirname "$file_dir")
            [ "$file_parent" = "$file_dir" ] && break
            file_dir="$file_parent"
        done
        # `--is-inside-work-tree` (not just symbolic-ref): a DETACHED worktree
        # holding the file must take the unresolvable arm below, never fall
        # back to the cwd's branch — that is the mis-keying this fixes.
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

# ---- Merge/rebase carve-out: conflict resolution is genuinely
# parent work — allow and do NOT consume the budget. MERGE_HEAD / REBASE_HEAD
# (and the rebase-merge / rebase-apply dirs) live in the CURRENT worktree's
# git dir; `rev-parse --git-path` resolves each against it and is made
# absolute below if git emits a relative path.
gitpath() {  # gitpath <name> — absolute path of a worktree git-dir entry, or empty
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
# Evaluate each probe independently (CR r1 glm-3): the previous form gated
# the whole carve-out on `[ -n "$merge_head" ]`, so a failure of JUST the
# MERGE_HEAD probe silently disabled the REBASE_HEAD / rebase-merge /
# rebase-apply carve-outs too — a rebase in progress would then consume the
# budget (or be denied) because one rev-parse call failed. A probe that
# fails to resolve contributes nothing; the others still speak for
# themselves, and with no positive evidence from any probe the budget logic
# below fail-opens as usual.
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

# The repo's default branch is never a PR — and an on-main edit is already
# owned by block-edit-on-main.sh. Charging it would re-create the permanently
# spent "main" record. origin/HEAD is AUTHORITATIVE where it resolves; the
# main/master conventional names are only the fallback for a repo (or a
# throwaway fixture) that has no origin/HEAD (CR r1 codex-2: applying the
# literals unconditionally would leave a legitimate PR branch NAMED main or
# master untracked in a repo whose real default is something else).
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
    # Resolved, but not a PR branch — same allow + advisory arm as an
    # unresolvable branch, and no spend recorded against the default branch.
    fire_log allow-default-branch
    jq -nc --arg ctx "You are the dispatching parent; this looks like implementation. Dispatch it to a worker lane (CLAUDE.md subagent policy) — one trivial CR-fix exemption per PR already spent? (branch '$branch' resolved from $branch_src is the repo's default branch, not a PR — inline budget not tracked for this edit)" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi
case "$branch" in
    ""|HEAD)
        # Unresolvable/detached branch — allow, but keep the phase-1 advisory
        # visible so a qualifying edit never passes in total silence.
        fire_log allow-no-branch
        jq -nc --arg ctx "You are the dispatching parent; this looks like implementation. Dispatch it to a worker lane (CLAUDE.md subagent policy) — one trivial CR-fix exemption per PR already spent? (branch unresolvable from $branch_src — inline budget not tracked for this edit)" \
            '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
        exit 0
        ;;
esac

# ---- Per-branch budget state ----
# Convention: cr-pending/<branch> + cr-prior-blocking/<branch> — branch-scoped
# state under the SHARED git-common-dir, so the budget is visible from every
# worktree in the checkout and keyed per PR (branch), never per round. The
# KEY is the branch percent-encoded into ONE filename segment (CR r1):
# branch names contain '/', and the raw-branch-as-path form this ticket
# shipped first let one branch's state occupy another's path — spending
# `feat/x` did `mkdir -p <base>/feat`, exactly where a branch literally
# named `feat` keeps its state FILE (false DENY on feat's first edit), and
# in the inverse order feat's state file blocked feat/x's mkdir entirely,
# leaving that branch's budget permanently unenforceable. Injective
# encoding: '%' -> '%25' first, then '/' -> '%2F' — no encoded key contains
# '/', so no branch's state can ever be a path prefix of another's, and the
# state base holds only flat files (no per-spend mkdir). State written by
# the pre-encoding scheme (nested raw-branch paths) is orphaned — inert, and
# an orphan fails OPEN (that branch simply gets a fresh exemption), the safe
# direction for a guard whose deny demands positive evidence. The file has
# no lifecycle management by design: presence = spent; a stale entry for a
# deleted branch is inert (and /worktree refuses to reuse a merged-PR
# branch name).
# ORCH_GUARD_STATE_DIR overrides the base dir (test seam only).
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
    # FIRST qualifying inline edit on this branch: spend the ONE per-PR
    # exemption — record it, then allow with an advisory that it is spent.
    # `-f` (not `-e`): only the state FILE is positive evidence of a spend —
    # anything else at the path (e.g. a directory left by external
    # tampering; the flat-key scheme itself never creates one) reads as
    # unspent, which fail-opens. If the write FAILS, say so plainly (CR r1
    # codex-1): the advisory must not claim a spend that did not happen —
    # later edits will not be denied, because nothing was recorded. The
    # allow stands either way (fail-open is the correct posture here).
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
    # permissionDecision:"allow" is the phase-1 idiom this hook shipped with
    # (052711a0: auto-approve-safe-bash.sh / guard-memory-capture.sh
    # precedent) — verified against the pre-branch advisory version before
    # keeping it: NOT a permission widened by the deny gate.
    jq -nc --arg ctx "$first_ctx" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi

# ---- Retry allowance (CR r1 glm-4) ----
# The exemption is recorded at PreToolUse — on INTENT, not outcome — so a
# tool-level failure of the first edit (e.g. an Edit old_string mismatch)
# used to spend the budget and deny the legitimate retry. Recording on
# success instead would need a PostToolUse hook, i.e. new .claude/settings
# .json wiring (out of scope for this ticket), so the in-scope fix: an
# IDENTICAL retry — same session, same path as the recorded spend — does
# not hit the deny. Session-scoped by design: a LATER session editing the
# same file is new work, not a retry, and still denies (the per-PR budget
# must not reset on every continuation session); path-scoped likewise (a
# different file in the same session denies). The residual looseness —
# unlimited same-session edits to the ONE exempted file — bounds a "trivial
# CR-fix" fairly: it is one file in one sitting, everything else dispatches
# (or takes the audited INLINE_IMPL_OK override).
spent_session=$(jq -r '.session // empty' "$state_path" 2>/dev/null || true)
spent_path=$(jq -r '.path // empty' "$state_path" 2>/dev/null || true)
if [ "$spent_session" = "$session_id" ] && [ "$spent_path" = "$path" ]; then
    fire_log retry-allow
    retry_ctx="Same file, same session as the recorded per-PR inline exemption — allowed as a retry of that edit (e.g. after a tool-level failure), no new spend. A different file, or a later session, must dispatch instead via the Agent tool with an explicit model tier (CLAUDE.md subagent policy; impl routes to native Claude subagents only, not scripts/telegram/dispatch-lane.sh)"
    jq -nc --arg ctx "$retry_ctx" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:$ctx}}'
    exit 0
fi

# ---- Budget spent: DENY. The message must leave the parent
# with a sanctioned path that is EASIER than inline: the ready-to-run lane
# dispatcher, plus the ESCALATION answer for the round-guard hole (a
# refusal of the selected lane is NOT licence to implement inline
# — choose a higher-tier lane via --lane or the Fable tier instead), plus the
# audited override.
spent_ts=$(jq -r '.ts // "earlier"' "$state_path" 2>/dev/null || true)
# The state file is UNTRUSTED on-disk input (CR r1 glm-6): whitelist the
# exact ISO-UTC shape this hook itself writes before the value reaches the
# model-facing deny reason — crafted content under .git must not become
# model-visible text. Anything else (including empty, on an unreadable
# file) displays as "earlier".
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
# Structured deny on stdout (overrides the exit code where parsed) AND exit 2
# + stderr (the documented blocking channel) — deny on both channels.
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
