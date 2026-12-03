#!/usr/bin/env bash
# guard-chief-dispatch.sh — PreToolUse hook (matcher "Agent"):
# structural fence for operator ruling 20 — PR/ticket-shaped work dispatched
# FROM A CHIEF session must go to an armed DETACHED session with a mission
# doc (bash scripts/handover/arm-resume.sh), never an in-process Agent-tool
# subagent. In-process subagents die with the parent, are not relaunchable,
# and their reports land in the parent's own context — none of that survives
# a chief session ending, and a chief dying mid-flight loses the work
# outright. Agent-tool dispatch from a chief stays sanctioned for bounded
# read-only research; this hook targets only the ship-flow shape.
#
# This is the CLAUDE.md "second drift" escalation: the ruling stood verbatim
# in its own handover chain and still drifted TWICE — most recently a chief
# dispatching four PR-shaped writer workers as in-process subagents on
# 2026-08-31. Per root CLAUDE.md's "Adding a rule": first drift is signal, on
# the SECOND escalate to a hook/gate/classifier, never to stronger prose.
#
# DENY SEMANTICS: refuse only when BOTH hold —
#   1. the session is CHIEF-shaped (see "Chief detection" below), AND
#   2. the Agent dispatch's description+prompt match markers from AT LEAST
#      TWO DISTINCT ship-flow marker families (worktree / pr-open / cr-gate;
#      see below). A single-family match (a review brief that merely mentions
#      CodeRabbit, say) is deliberately NOT enough — the two-family
#      conjunction is the false-positive budget that keeps bounded read-only
#      research dispatches frictionless.
# Always-allow carve-outs, checked BEFORE the family count: subagent_type
# "Explore" (the read-only search agent) — a real, STRUCTURAL read-only
# lane, not a claim made in prompt text — and the two pinned repo agents below.
#
# THERE IS DELIBERATELY NO PROMPT-TEXT READ-ONLY CARVE-OUT. Every such
# carve-out leaks, in three different ways:
#   - a partial-scope MODE alternative (`do not edit <X>`) matches a
#     genuine writer brief with a "do not edit the docs" aside.
#   - a MODE-vs-OUTPUT principle (`analysis only` / `plan only` kept,
#     `return … recommendation` / `produce … plan` dropped) still leaves
#     OUTPUT-shaped forms that a writer brief can end with ("create a
#     worktree, open the PR, then return recommendations").
#   - even MODE-only forms leak, because the phrase can govern a
#     subordinate CLAUSE rather than the whole dispatch ("perform read-only
#     analysis first, THEN <full ship flow>").
# Distinguishing "discusses the ship flow" from "orders the ship flow, with
# a read-only-sounding clause up front" is intent detection — a regex over
# prompt text cannot do it here. So there is none. The two carve-outs below are the only
# ones left, and both are load-bearing (structural / audited), never
# spoofable by the dispatch's own prompt text:
#   * subagent_type: Explore, or judge-ro (a
#     repo agent whose frontmatter pins tools Read, Bash (Grep, Glob optional), or that
#     line plus Write, checked at dispatch; guard-judge-write-scope.sh confines
#     that Write to a judge dir judge-dir.sh made), or
#     brief-drafter (a repo agent whose frontmatter pins tools
#     Read, Write, Edit, Bash; its job is writing brief files for the chief,
#     and its prompt forbids launch, commit, push and PR. Each such dispatch
#     is appended to the CHIEF_DISPATCH_LOG audit log best-effort: a failed
#     write never blocks the dispatch)
#   * CHIEF_DISPATCH_OK=1 (see "Escape hatches" below)
# A genuinely read-only dispatch uses one of those two; the deny message
# names both.
#
# Chief detection (ordered, cheap, fail-open — unknown means NOT chief):
#   1. HIMMEL_SESSION_ROLE (set in the LAUNCHING shell; session-sticky — a
#      per-call prefix does not reach a hook process). "console" or "chief"
#      (case-insensitive) => chief-shaped. Any other non-empty value =>
#      NOT chief, decided, stop — an explicit non-chief marker always
#      wins immediately, before the transcript is even read.
#   2. Otherwise, a BOUNDED head read of transcript_path (the launch prompt
#      lives in the first turns) —
#      default CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES leading JSONL lines,
#      scoped to the FIRST entry whose "type" is "user", further scoped to
#      the FIRST handover-doc path NAMED in that turn's own text (in order —
#      the launch prompt loads exactly one doc, and it is the first path
#      named; a LATER mention, e.g. a mission doc naming the chief worker's
#      own doc further down the same turn, is not evidence of loading and
#      does not count) — chief-shaped only if THAT
#      first path's basename matches *-chief.md or *-chief.md. Scoping to the first
#      user turn (not the raw file head) matters: a system prompt, a tool
#      result, or an assistant turn merely MENTIONING such a path must not
#      count, only the session's own actual launch turn. This
#      is a best-effort, explicitly-unsupported transcript read: a
#      wrong read only ever costs a missed fire (fail-open), never a false
#      deny, because it is one signal among an AND-of-two-conditions gate.
#   3. Otherwise: NOT chief. A missing/unreadable/unparseable transcript,
#      or no user turn found in the bound, allows.
# Test seam: the payload's own transcript_path field IS the seam (point it at
# a fixture in a test); CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES tunes the
# bound.
#
# Escape hatches (set in the shell that LAUNCHED Claude Code; session-sticky):
#   CHIEF_DISPATCH_OK=1       deliberate one-session carve-out
#   CHIEF_DISPATCH_DISABLE=1  emergency kill switch
# Both are LOUD — warned on stderr and appended to CHIEF_DISPATCH_LOG
# (default ~/.claude/chief-dispatch-guard/overrides.jsonl), best-effort,
# mirroring guard-implementor-dispatch.sh's log_override().
#
# This is a WORKFLOW fence (scripts/hooks/CLAUDE.md's fail-open-vs-closed
# rule), not a security fence: it must never be the reason an unrelated
# dispatch can't run. Bash 3.2-compatible. Exit codes: 0 allow; 2 refuse.
set -uo pipefail

warn() { echo "guard-chief-dispatch: $*" >&2; }

# grepq <text> [grep-args...] — never `printf | grep -q` under pipefail; see
# guard-implementor-dispatch.sh's identical helper for the SIGPIPE rationale
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

input=$(cat 2>/dev/null || true)

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-chief-dispatch.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
# log_record <name> — append one audit line to CHIEF_DISPATCH_LOG, best-effort
log_record() {
    local override="$1" log now session subagent log_dir
    log="${CHIEF_DISPATCH_LOG:-${HOME:-}/.claude/chief-dispatch-guard/overrides.jsonl}"
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf 'unknown')
    session=""
    subagent=""
    log_dir=$(dirname "$log" 2>/dev/null || true)
    if [ -n "$log_dir" ]; then
        mkdir -p "$log_dir" 2>/dev/null || true
    fi
    if command -v jq >/dev/null 2>&1; then
        session=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
        subagent=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null || true)
        jq -nc --arg ts "$now" --arg o "$override" --arg s "$session" --arg a "$subagent" \
            '{ts:$ts,override:$o,session:$s,subagent_type:$a}' >> "$log" 2>/dev/null || true
    else
        printf '{"ts":"%s","override":"%s","session":"","subagent_type":""}\n' \
            "$now" "$override" >> "$log" 2>/dev/null || true
    fi
    LOG_PATH="$log"
}

log_override() {
    log_record "$1"
    warn "$1=1 — allowing by explicit session override; audit log: $LOG_PATH"
}

# Each escape hatch lifts the guard when set to a non-falsy value; a set falsy
# value (0, false, no, off) keeps the guard on.
for hatch in CHIEF_DISPATCH_OK CHIEF_DISPATCH_DISABLE; do
    case "${!hatch:-}" in
        ''|0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]|[Oo][Ff][Ff]) ;;
        *) log_override "$hatch"; exit 0 ;;
    esac
done

command -v jq >/dev/null 2>&1 || { warn "jq not on PATH — allowing (fail-open)"; exit 0; }
[ -n "$input" ] || exit 0

if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    warn "cannot parse hook input — allowing (fail-open)"
    exit 0
fi
[ "$tool" = "Agent" ] || exit 0

# Read the raw value: $(...) strips trailing newlines, so a type of
# "brief-drafter\n" would compare equal. The sentinel keeps them; jq adds one.
subagent_type=$({ printf '%s' "$input" | jq -r '.tool_input.subagent_type | select(type == "string") // empty' 2>/dev/null || true; printf x; })
subagent_type="${subagent_type%x}"
subagent_type="${subagent_type%$'\n'}"
# judge-ro and brief-drafter are matched exactly and keep their lane only
# while the project agent file has one tools: line, exactly an expected one
# (judge-ro: Read, Bash (with or without Grep, Glob), or that line plus Write, which
# guard-judge-write-scope.sh confines to a judge dir judge-dir.sh made;
# brief-drafter: Read, Write, Edit, Bash). A file that grants more, or no file,
# gets none.
agent_pinned() {
    local f
    f="$(dirname "${BASH_SOURCE[0]}")/../../.claude/agents/$1.md"
    [ -f "$f" ] && [ -r "$f" ] || return 1
    [ "$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit } /^tools:/ { n++; t = $0 } END { if (n == 1) print t }' "$f")" = "tools: $2" ]
}
case "$subagent_type" in
    Explore) exit 0 ;;
    judge-ro)
        agent_pinned "$subagent_type" 'Read, Grep, Glob, Bash' && exit 0
        agent_pinned "$subagent_type" 'Read, Grep, Glob, Bash, Write' && exit 0
        agent_pinned "$subagent_type" 'Read, Grep, Glob, Bash, Write, WebFetch, WebSearch' && exit 0
        agent_pinned "$subagent_type" 'Read, Bash' && exit 0
        agent_pinned "$subagent_type" 'Read, Bash, Write' && exit 0
        agent_pinned "$subagent_type" 'Read, Bash, Write, WebFetch, WebSearch' && exit 0 ;;
    closure-writer)
        agent_pinned "$subagent_type" 'Read, Edit' && exit 0 ;;
    closure-critic)
        agent_pinned "$subagent_type" 'Read, Bash, Write' && exit 0 ;;
    brief-drafter)
        if agent_pinned "$subagent_type" 'Read, Write, Edit, Bash' \
            || agent_pinned "$subagent_type" 'Read, Write, Edit, Bash, WebFetch, WebSearch'; then
            log_record brief-drafter-dispatch
            exit 0
        fi ;;
esac

text=$(printf '%s' "$input" | jq -r '[.tool_input.description, .tool_input.prompt] | map(select(type == "string")) | join("\n")' 2>/dev/null || true)
[ -n "$text" ] || exit 0

# ---- ship-flow marker families (case-insensitive; each an independent signal) ----
worktree_match=0
grepq "$text" -Eqi '\.claude/worktrees|clean-garden\.sh|git worktree|/worktree|create a worktree' && worktree_match=1
pr_open_match=0
grepq "$text" -Eqi 'gh pr create|open (the |a )pr([^[:alnum:]_]|$)|gh pr edit' && pr_open_match=1
cr_gate_match=0
grepq "$text" -Eqi '/pr-check|pr-check|cr-clean|clear-review-marker|coderabbit' && cr_gate_match=1
family_count=$((worktree_match + pr_open_match + cr_gate_match))

# ---- chief detection (see header) ----
is_chief=0
role_lc=$(printf '%s' "${HIMMEL_SESSION_ROLE:-}" | tr '[:upper:]' '[:lower:]')
if [ -n "$role_lc" ]; then
    case "$role_lc" in console|chief) is_chief=1 ;; esac
else
    transcript_path=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null || true)
    if [ -n "$transcript_path" ] && [ -f "$transcript_path" ]; then
        # Scope the scan to the FIRST USER TURN only, not the raw file head —
        # a raw byte-head scan classified ANY session as chief the instant
        # early content merely MENTIONED a handover-chief path (a doc, a
        # quoted brief, a tool result, an assistant turn, another worker's
        # mission text), which is the launch prompt for nobody. Read a
        # bounded number of leading JSONL LINES (not bytes — a byte cutoff
        # can truncate the last line into invalid JSON; a line cutoff never
        # does, since head -n only ever emits whole lines), find the FIRST
        # entry whose top-level "type" is "user", and match only that
        # entry's own message text. A system prompt, a tool result, or an
        # assistant turn mentioning the path no longer counts. No user turn
        # in the bound, or an unparseable line, is NOT chief (fail-open).
        head_lines="${CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES:-40}"
        first_user_text=""
        while IFS= read -r line; do
            entry_type=$(printf '%s' "$line" | jq -r '.type // empty' 2>/dev/null || true)
            if [ "$entry_type" = "user" ]; then
                # Stop HERE unconditionally — this is the turn to judge,
                # whether or not it produced any text. Continuing past an
                # empty/non-text first user turn to a LATER one would judge
                # the wrong turn; empty text simply
                # fails the match below, which is NOT chief (fail-open).
                first_user_text=$(printf '%s' "$line" | jq -r '
                    (.message.content) as $c
                    | if ($c | type) == "string" then $c
                      elif ($c | type) == "array" then ($c | map(.text? // empty) | join("\n"))
                      else empty end' 2>/dev/null || true)
                break
            fi
        done < <(head -n "$head_lines" "$transcript_path" 2>/dev/null || true)
        # Require a LOADED HANDOVER-DOC PATH, not a bare filename mention: an
        # unbroken run of path-like characters spanning "handover" (any
        # segment containing it, e.g. "handovers"), a path separator, and a
        # filename ending ".md" — the shape of a real
        # handovers/<user>/<repo>/…-chief.md load line. A bare grep for
        # `*-chief.md` alone false-positived on ANY session that read this
        # hook's own header, docs/internals/enforcement.md's guard section, or
        # this hook's test fixtures (all of which mention the glob in prose,
        # not as a path) — the exact false-positive the two-family
        # conjunction was supposed to make impossible. Natural-language prose
        # cannot satisfy this: the character class excludes spaces and JSON
        # escape backslashes, so "handover-doc path whose basename matches
        # *-chief.md" never bridges the gap. The separator class accepts
        # BOTH "/" and "\" — this repo runs on
        # Windows/Git-Bash, jq has already decoded any JSON-escaped
        # backslash by the time this matches, and a native Windows handover
        # path (…\handovers\…\X-chief.md) must still be recognised.
        # This already works as-is (POSIX bracket
        # expressions treat "\" as a literal, not an escape); `\\` below is
        # cosmetic hardening only, spelling the class unambiguously so it
        # does not depend on that POSIX-vs-other-regex-flavor nuance.
        #
        # A MATCH anywhere in the turn is not proof of
        # LOADING. A mission doc routinely names the chief worker and ITS
        # doc further down the same turn ("load W1-mission.md ... report to
        # the chief worker, doc 31P-chief.md") — that is a false deny of an
        # ordinary armed worker's own dispatches, not a real chief session.
        # The launch prompt loads exactly one doc, and it is the FIRST path
        # named — so extract every handover-doc path in the turn, in order
        # (grep -o preserves match order; `| head -n 1` takes the first),
        # and the session is chief-shaped only if THAT path's basename
        # ends "-chief.md". A later chief-doc mention, after a
        # different doc has already been named, no longer counts.
        # HIMMEL_SESSION_ROLE remains the PRIMARY, exact signal (checked
        # above, before any transcript is read) — this whole block is only
        # the fallback for a session launched without it, and this rule
        # makes that fallback's failure mode a miss, not a false deny.
        first_doc_path=""
        if [ -n "$first_user_text" ]; then
            first_doc_path=$(printf '%s' "$first_user_text" | grep -Eoi 'handover[A-Za-z0-9_./\\-]*[/\\][A-Za-z0-9_.-]*\.md' 2>/dev/null | head -n 1 || true)
        fi
        if [ -n "$first_doc_path" ] && grepq "$first_doc_path" -Eqi -- '-(console|chief)\.md$'; then
            is_chief=1
        fi
    fi
fi
[ "$is_chief" = "1" ] || exit 0

[ "$family_count" -ge 2 ] || exit 0

families=""
[ "$worktree_match" = "1" ] && families="${families}worktree,"
[ "$pr_open_match" = "1" ] && families="${families}pr-open,"
[ "$cr_gate_match" = "1" ] && families="${families}cr-gate,"
families="${families%,}"

deny_msg="You are a CHIEF session dispatching PR/ship-flow-shaped work ($families) as an
in-process Agent-tool subagent — DENIED. Arm a detached session instead (steps below).

In-process subagents die with the parent, are not relaunchable, and their reports land in the
parent's own context — none of that survives a chief session ending, and a chief dying
mid-flight loses the work outright.

Do this instead:
  1. Write a mission doc into the handover state repo.
  2. Arm a detached session against it:
       bash scripts/handover/arm-resume.sh --time smart --handover <path-to-mission-doc>
     (--time smart is the usage-aware slot: relaunch ASAP once the bank has headroom, else at
     the binding window's reset; the handover file's resume_cwd: frontmatter sets the working
     directory.)

Genuinely read-only work has two structural options, neither spoofable by prompt text (a
prompt-text read-only claim is NOT a carve-out here — three CR rounds proved it leaks):
  * dispatch with subagent_type: Explore (or judge-ro for a judge call), or
  * relaunch with CHIEF_DISPATCH_OK=1 in the launching shell
    (audited; a per-call prefix does not reach this hook).

Drafting worker briefs is a separate allowance: dispatch with subagent_type: brief-drafter
(its agent file must pin tools Read, Write, Edit, Bash, WebFetch, WebSearch, or the line without the last two; each dispatch is logged best-effort)."

reason=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason='"guard-chief-dispatch: chief session denied a ship-flow-shaped Agent dispatch"'
# Belt-and-braces deny: structured permissionDecision:"deny" on stdout PLUS
# exit 2 + stderr (see orchestrator-inline-guard.sh for the same idiom).
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$deny_msg" >&2
exit 2
