#!/usr/bin/env bash
# Tests for scripts/hooks/guard-chief-dispatch.sh.
#
# Usage: bash scripts/hooks/test-guard-chief-dispatch.sh
set -uo pipefail

# grepq <text> [grep-args...] — never `printf | grep -q` under pipefail
#
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-chief-dispatch.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-chief-guard.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

BASH_ABS=$(command -v bash)
if [ -z "$BASH_ABS" ]; then
    echo "FATAL: cannot resolve bash on PATH" >&2
    exit 1
fi

pass=0
fail=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "ok   $label (rc=$actual)"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        fail=$((fail + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — missing '$needle'"
        echo "  actual: $haystack"
        fail=$((fail + 1))
    fi
}

assert_empty() {
    local label="$1" actual="$2"
    if [ -z "$actual" ]; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected empty, got: $actual"
        fail=$((fail + 1))
    fi
}

# payload <subagent_type> <description> <prompt> [transcript_path]
payload() {
    jq -nc --arg st "$1" --arg d "$2" --arg p "$3" --arg tp "${4:-}" \
        '{tool_name:"Agent",session_id:"sess-test",transcript_path:$tp,tool_input:{subagent_type:$st,description:$d,prompt:$p}}'
}

# feed stdin via redirection, never a pipe — a fail-open exit
# (e.g. `command -v jq || exit 0`) can close the read end before the writer
# finishes, turning the writer's EPIPE into the pipeline's rc under pipefail.
run_hook() {
    local name="$1" json="$2"; shift 2
    printf '%s' "$json" >"$TMP/in-$name"
    env "$@" "$BASH_ABS" "$HOOK" \
        <"$TMP/in-$name" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

combined_output() {
    cat "$TMP/out-$1" "$TMP/err-$1" 2>/dev/null
}

# --- transcript fixtures ---
CHIEF_TRANSCRIPT="$TMP/worker-chief.md-loaded.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"Loaded handover: handovers/yotam/himmel/worker-chief.md — resume from there."}}' > "$CHIEF_TRANSCRIPT"

WORKER_SESSION_TRANSCRIPT="$TMP/worker-w1-normal.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"Loaded handover: handovers/yotam/himmel/HIMMEL-2323-w1.md — implement the guard."}}' > "$WORKER_SESSION_TRANSCRIPT"

MISSING_TRANSCRIPT="$TMP/does-not-exist.jsonl"

# The transcript scan must require a
# LOADED HANDOVER-DOC PATH, not a bare "*-chief.md" mention — a session
# that merely READ this hook's own header (which discusses "*-chief.md" in
# prose) must not be classified chief-shaped.
SELF_REFERENCE_TRANSCRIPT="$TMP/self-reference.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"tool_result: a loaded handover-doc path whose basename matches *-chief.md"}}' > "$SELF_REFERENCE_TRANSCRIPT"

BARE_FILENAME_TRANSCRIPT="$TMP/bare-filename.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"See notes-chief.md for context."}}' > "$BARE_FILENAME_TRANSCRIPT"

REAL_HANDOVER_TRANSCRIPT="$TMP/real-handover.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"Loaded handover: /home/yotamleo/state/handovers/yotamleo/himmel/HIMMEL-2323-chief.md — resume from there."}}' > "$REAL_HANDOVER_TRANSCRIPT"  # leak-allow: home-path operator username in a dispatch fixture

# The scan must be scoped to
# the FIRST USER TURN, not any early line — a system prompt, tool result, or
# assistant turn merely mentioning a handover-chief path must not count.
ASSISTANT_TURN_TRANSCRIPT="$TMP/assistant-turn-only.jsonl"
printf '%s\n' \
    '{"type":"assistant","message":{"content":"noting path /home/x/state/handovers/yotamleo/himmel/other-chief.md for later"}}' \
    '{"type":"user","message":{"content":"Just get started on the usual thing."}}' \
    > "$ASSISTANT_TURN_TRANSCRIPT"

NO_USER_TURN_TRANSCRIPT="$TMP/no-user-turn.jsonl"
printf '%s\n' \
    '{"type":"system","message":{"content":"session init"}}' \
    '{"type":"assistant","message":{"content":"handovers/yotamleo/himmel/other-chief.md noted"}}' \
    > "$NO_USER_TURN_TRANSCRIPT"

# [codex-2]: a native Windows path (backslash separators).
WINDOWS_PATH_TRANSCRIPT="$TMP/windows-path.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"Loaded handover: C:\\state\\handovers\\yotamleo\\himmel\\HIMMEL-2323-chief.md"}}' > "$WINDOWS_PATH_TRANSCRIPT"

# [codex-3]: the FIRST user entry has empty content; a LATER user turn
# carries the chief path. Must judge the first (empty) turn only, so this
# must NOT be chief.
EMPTY_FIRST_USER_TRANSCRIPT="$TMP/empty-first-user.jsonl"
printf '%s\n' \
    '{"type":"user","message":{"content":[]}}' \
    '{"type":"user","message":{"content":"Loaded handover: handovers/yotamleo/himmel/HIMMEL-2323-chief.md — resume from there."}}' \
    > "$EMPTY_FIRST_USER_TRANSCRIPT"

# A mission doc routinely NAMES the chief worker and its
# doc further down the same turn — that mention is not evidence of LOADING.
# The doc actually being loaded is the FIRST path named (the mission doc).
MISSION_THEN_CHIEF_MENTION_TRANSCRIPT="$TMP/mission-then-console-mention.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"load handovers/yotamleo/himmel/W1-mission.md overnight mode. Report to the chief worker whose doc is handovers/yotamleo/himmel/31P-chief.md when done."}}' > "$MISSION_THEN_CHIEF_MENTION_TRANSCRIPT"

# Two non-chief handover docs named; no chief anywhere in the turn.
TWO_MISSION_DOCS_TRANSCRIPT="$TMP/two-mission-docs.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"load handovers/yotamleo/himmel/W1-mission.md, cross-reference handovers/yotamleo/himmel/W2-notes.md, and proceed."}}' > "$TWO_MISSION_DOCS_TRANSCRIPT"

SHIP_FLOW_PROMPT='Create a worktree at .claude/worktrees/fix-x, land the change, then run gh pr create --title x, then run /pr-check to get it CR-clean.'
ONE_FAMILY_PROMPT='Review this and check for any CodeRabbit-flagged issues in the diff.'
RESEARCH_PROMPT='Investigate how the worktree lifecycle works; report findings only, no changes.'
# Exercise the POSIX-boundary "open a PR" phrasing directly
# (previously relied on a GNU-only \b).
OPEN_A_PR_PROMPT='Create a worktree at .claude/worktrees/fix-x and open a PR for it.'
# There is no prompt-text read-only carve-out any
# more (every version of it leaked a different way —
# see the hook's own header). This prompt genuinely DISCUSSES the ship flow
# rather than ordering it, which is exactly the shape the deleted carve-out
# used to rescue — it must now refuse like any other >=2-family match.
READONLY_DISCUSS_NOW_DENIES='Read-only. Review how the .claude/worktrees flow and the gh pr create step work, then report.'
# Even a MODE declaration ("read-only analysis" / "do
# analysis only") governing a subordinate CLAUSE, with a full ship-flow
# instruction following it, must refuse — the deleted carve-out could not
# tell "this whole brief is read-only" from "this whole brief is a writer
# brief with a read-only-sounding clause up front", and it leaked exactly
# that way.
READONLY_ANALYSIS_CLAUSE_BYPASS="Perform read-only analysis first, then ${SHIP_FLOW_PROMPT}"
ANALYSIS_ONLY_CLAUSE_BYPASS="Do analysis only on the config, then ${SHIP_FLOW_PROMPT}"

echo "=== DENY: chief-shaped + >=2 ship-flow families ==="

RC1=$(run_hook env-chief-worktree-propen "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "env chief + worktree + gh pr create refuses" 2 "$RC1"
assert_contains "deny names the exact arm-resume.sh replacement" "bash scripts/handover/arm-resume.sh --time smart --handover <path-to-mission-doc>" "$(combined_output env-chief-worktree-propen)"
assert_contains "deny states in-process subagents die with the parent" "die with the parent" "$(combined_output env-chief-worktree-propen)"
assert_contains "deny names CHIEF_DISPATCH_OK override" "CHIEF_DISPATCH_OK=1" "$(combined_output env-chief-worktree-propen)"
if grepq "$(combined_output env-chief-worktree-propen)" -iE 'ruling|HIMMEL-[0-9]'; then
    echo "FAIL deny cites an internal ruling or ticket number"
    fail=$((fail + 1))
else
    echo "ok   deny cites no internal ruling or ticket number"
    pass=$((pass + 1))
fi

RC2=$(run_hook transcript-chief-propen-crgate "$(payload general-purpose 'ship it' 'gh pr create --title x; then run /pr-check' "$CHIEF_TRANSCRIPT")")
assert_rc "transcript-detected chief + pr-open + cr-gate refuses" 2 "$RC2"

RC3=$(run_hook env-chief-worktree-crgate "$(payload general-purpose 'ship it' 'Create a worktree at .claude/worktrees/fix-x and get it CR-clean via /pr-check.')" HIMMEL_SESSION_ROLE=chief)
assert_rc "env chief + worktree + cr-gate (third pairing) refuses" 2 "$RC3"

RC3A=$(run_hook real-handover-path-survives "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$REAL_HANDOVER_TRANSCRIPT")")
assert_rc "real handovers/.../HIMMEL-2323-chief.md load line + full ship-flow prompt still refuses (tightened regex positive survives)" 2 "$RC3A"

CHIEF_NAMED_TRANSCRIPT="$TMP/chief-named.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"Loaded handover: handovers/yotamleo/himmel/HIMMEL-nextleg-2026-10-25A-roadmap-chief.md — resume from there."}}' > "$CHIEF_NAMED_TRANSCRIPT"
RC3B=$(run_hook chief-named-doc "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$CHIEF_NAMED_TRANSCRIPT")")
assert_rc "a *-chief.md load line + full ship-flow prompt refuses like a *-console.md one" 2 "$RC3B"

RC_OPENPR=$(run_hook open-a-pr-boundary "$(payload general-purpose 'ship it' "$OPEN_A_PR_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "codex-3: 'open a PR' (POSIX boundary, no GNU \\b) + worktree refuses" 2 "$RC_OPENPR"

RC_WINPATH=$(run_hook windows-path-survives "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$WINDOWS_PATH_TRANSCRIPT")")
assert_rc "codex-2: native Windows backslash handover path in the first user turn still refuses" 2 "$RC_WINPATH"

RC_READONLY_DISCUSS=$(run_hook readonly-discuss-now-denies "$(payload general-purpose 'ship it' "$READONLY_DISCUSS_NOW_DENIES")" HIMMEL_SESSION_ROLE=chief)
assert_rc "CR round 3: deliberate posture change — the prompt-text read-only carve-out is DELETED, so a brief DISCUSSING the ship flow now refuses like any other; use subagent_type Explore or CHIEF_DISPATCH_OK=1 instead" 2 "$RC_READONLY_DISCUSS"

RC_READONLY_CLAUSE=$(run_hook readonly-analysis-clause-bypass "$(payload general-purpose 'ship it' "$READONLY_ANALYSIS_CLAUSE_BYPASS")" HIMMEL_SESSION_ROLE=chief)
assert_rc "CR round 3 codex-2: 'perform read-only analysis first, then <ship flow>' — a MODE clause governing part of a writer brief — still refuses" 2 "$RC_READONLY_CLAUSE"

RC_ANALYSIS_ONLY_CLAUSE=$(run_hook analysis-only-clause-bypass "$(payload general-purpose 'ship it' "$ANALYSIS_ONLY_CLAUSE_BYPASS")" HIMMEL_SESSION_ROLE=chief)
assert_rc "CR round 3 codex-2: 'do analysis only on the config, then <ship flow>' still refuses" 2 "$RC_ANALYSIS_ONLY_CLAUSE"

echo "=== ALLOW: false-positive budget ==="

RC_EMPTY_FIRST_USER=$(run_hook empty-first-user-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$EMPTY_FIRST_USER_TRANSCRIPT")")
assert_rc "codex-3: empty first user turn is judged (not skipped past to a later user turn) — NOT chief" 0 "$RC_EMPTY_FIRST_USER"

RC_ASSISTANT_TURN=$(run_hook assistant-turn-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$ASSISTANT_TURN_TRANSCRIPT")")
assert_rc "codex-2: chief path mentioned only in an assistant turn (not the first user turn) is NOT chief-shaped" 0 "$RC_ASSISTANT_TURN"

RC_NO_USER_TURN=$(run_hook no-user-turn-fails-open "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$NO_USER_TURN_TRANSCRIPT")")
assert_rc "codex-2: transcript with no user turn at all fails open (NOT chief)" 0 "$RC_NO_USER_TURN"

RC_MISSION_THEN_MENTION=$(run_hook mission-then-chief-mention-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$MISSION_THEN_CHIEF_MENTION_TRANSCRIPT")")
assert_rc "CR round 4 codex-1: mission doc loaded first, chief worker's doc only MENTIONED later in the same turn — NOT chief (the false deny this round closes)" 0 "$RC_MISSION_THEN_MENTION"

RC_TWO_MISSION_DOCS=$(run_hook two-mission-docs-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$TWO_MISSION_DOCS_TRANSCRIPT")")
assert_rc "two non-chief handover docs named, no chief anywhere — NOT chief" 0 "$RC_TWO_MISSION_DOCS"

RC_ENV_WINS_OVER_MISSION=$(run_hook env-chief-wins-over-mission-doc "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$WORKER_SESSION_TRANSCRIPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "HIMMEL_SESSION_ROLE=chief still wins over a transcript whose first user turn loads a MISSION (non-chief) doc" 2 "$RC_ENV_WINS_OVER_MISSION"

RC_SELFREF=$(run_hook self-reference-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$SELF_REFERENCE_TRANSCRIPT")")
assert_rc "transcript quoting this hook's own *-chief.md prose is NOT chief-shaped (self-reference regression)" 0 "$RC_SELFREF"

RC_BAREFILE=$(run_hook bare_filename-not-chief "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$BARE_FILENAME_TRANSCRIPT")")
assert_rc "bare notes-chief.md filename mention (no handover path) is NOT chief-shaped" 0 "$RC_BAREFILE"

RC4=$(run_hook not-chief-full-shipflow "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$WORKER_SESSION_TRANSCRIPT")")
assert_rc "NOT chief (non-chief transcript) + full ship-flow prompt stays frictionless" 0 "$RC4"
assert_empty "armed worker dispatch is silent" "$(combined_output not-chief-full-shipflow)"

RC5=$(run_hook chief-research "$(payload general-purpose 'investigate' "$RESEARCH_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + bounded read-only research prompt (no markers) allowed" 0 "$RC5"
assert_empty "chief research is silent" "$(combined_output chief-research)"

RC6=$(run_hook chief-one-family "$(payload general-purpose 'review' "$ONE_FAMILY_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + only ONE family (CodeRabbit mention) allowed" 0 "$RC6"
assert_empty "chief one-family mention is silent" "$(combined_output chief-one-family)"

RC7=$(run_hook chief-explore "$(payload Explore 'ship it' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + subagent_type Explore + ship-flow markers allowed" 0 "$RC7"

RC7D=$(run_hook judge-ro "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + subagent_type judge-ro (new id, the repo's own agent file) + ship-flow markers allowed" 0 "$RC7D"

RC7E=$(run_hook judge-still-denied "$(payload judge 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge (not -ro) + ship-flow markers still denied" 2 "$RC7E"

RC7F=$(run_hook x-judge-ro "$(payload x-judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "x-judge-ro does not match the judge-ro carve-out" 2 "$RC7F"

# A copy of the hook beside its own .claude/agents, so a row can hand it an
# agent file the repo does not ship.
FT="$TMP/tree"
mkdir -p "$FT/scripts/hooks" "$FT/scripts/lib" "$FT/.claude/agents"
cp "$HOOK" "$FT/scripts/hooks/"
agent_md() { printf -- '---\nname: %s\ntools: %s\nmodel: opus\n---\n\nbody\n' "$1" "$2" > "$FT/.claude/agents/$1.md"; }
run_tree() { HOOK="$FT/scripts/hooks/guard-chief-dispatch.sh"; run_hook "$@"; }

agent_md judge-ro 'Read, Grep, Glob, Bash'
RC7G=$(run_tree tree-judge-ro-ro "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Grep/Glob/Bash allowed" 0 "$RC7G"

agent_md judge-ro 'Read, Grep, Glob, Bash, Write'
RC7H=$(run_tree tree-judge-ro-write "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Grep/Glob/Bash/Write allowed (guard-judge-write-scope.sh confines the Write)" 0 "$RC7H"

agent_md judge-ro 'Read, Grep, Glob, Bash, Write, WebFetch, WebSearch'
RC7HW=$(run_tree tree-judge-ro-web "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Grep/Glob/Bash/Write/WebFetch/WebSearch allowed" 0 "$RC7HW"

agent_md judge-ro 'Read, Grep, Glob, Bash, Write, WebFetch, WebSearch, Edit'
RC7HX=$(run_tree tree-judge-ro-web-edit "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro with the fetch tools plus Edit gets no read-only carve-out" 2 "$RC7HX"

agent_md judge-ro 'Read, Bash'
RC7N1=$(run_tree tree-judge-ro-narrow-ro "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Bash allowed" 0 "$RC7N1"

agent_md judge-ro 'Read, Bash, Write'
RC7N2=$(run_tree tree-judge-ro-narrow-write "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Bash/Write allowed" 0 "$RC7N2"

agent_md judge-ro 'Read, Bash, Write, WebFetch, WebSearch'
RC7N3=$(run_tree tree-judge-ro-narrow-web "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file pins Read/Bash/Write/WebFetch/WebSearch allowed" 0 "$RC7N3"

agent_md judge-ro 'Read, Bash, Write, WebFetch, WebSearch, Edit'
RC7N4=$(run_tree tree-judge-ro-narrow-edit "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro with the narrow fetch line plus Edit gets no read-only carve-out" 2 "$RC7N4"

agent_md judge-ro 'Read, Bash, Edit'
RC7N5=$(run_tree tree-judge-ro-narrow-bash-edit "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro pinning Read/Bash/Edit gets no read-only carve-out" 2 "$RC7N5"

agent_md judge-ro 'Read, Grep, Glob, Bash, Write, Edit'
RC7HE=$(run_tree tree-judge-ro-edit "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose agent file also declares Edit gets no read-only carve-out" 2 "$RC7HE"

rm -f "$FT/.claude/agents/judge-ro.md"
RC7J=$(run_tree tree-judge-ro-missing "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro with no agent file gets no read-only carve-out" 2 "$RC7J"

printf -- '---\nname: judge-ro\ntools: Read, Grep, Glob, Bash\ntools: Read, Write\n---\n' > "$FT/.claude/agents/judge-ro.md"
RC7K=$(run_tree tree-judge-ro-two-tools "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "judge-ro whose frontmatter repeats tools: gets no read-only carve-out" 2 "$RC7K"

agent_md console-judge-ro 'Read, Grep, Glob, Bash'
RC7L=$(run_tree tree-old-id "$(payload console-judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "console-judge-ro (old id, even with a read-only agent file) gets no read-only carve-out" 2 "$RC7L"
rm -f "$FT/.claude/agents/console-judge-ro.md"

RCCW=$(run_hook closure-writer-repo "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + closure-writer (the repo's own agent file) + ship-flow markers allowed" 0 "$RCCW"
RCCC=$(run_hook closure-critic-repo "$(payload closure-critic 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "chief + closure-critic (the repo's own agent file) + ship-flow markers allowed" 0 "$RCCC"

agent_md closure-writer 'Read, Edit'
assert_rc "closure-writer pinning Read/Edit allowed" 0 "$(run_tree tree-clw-ok "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
agent_md closure-writer 'Read, Edit, Write'
assert_rc "closure-writer that also grants Write gets no carve-out" 2 "$(run_tree tree-clw-write "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
agent_md closure-writer 'Read, Edit, Bash'
assert_rc "closure-writer that also grants Bash gets no carve-out" 2 "$(run_tree tree-clw-bash "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
agent_md closure-writer 'Read, Bash, Write'
assert_rc "closure-writer with the critic's tools line gets no carve-out" 2 "$(run_tree tree-clw-critic-tools "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
rm -f "$FT/.claude/agents/closure-writer.md"
assert_rc "closure-writer with no agent file gets no carve-out" 2 "$(run_tree tree-clw-missing "$(payload closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"

agent_md closure-critic 'Read, Bash, Write'
assert_rc "closure-critic pinning Read/Bash/Write allowed" 0 "$(run_tree tree-ccr-ok "$(payload closure-critic 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
agent_md closure-critic 'Read, Bash, Write, Edit'
assert_rc "closure-critic that also grants Edit gets no carve-out" 2 "$(run_tree tree-ccr-edit "$(payload closure-critic 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
agent_md closure-critic 'Read, Edit'
assert_rc "closure-critic with the writer's tools line gets no carve-out" 2 "$(run_tree tree-ccr-writer-tools "$(payload closure-critic 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"
rm -f "$FT/.claude/agents/closure-critic.md"
assert_rc "closure-critic with no agent file gets no carve-out" 2 "$(run_tree tree-ccr-missing "$(payload closure-critic 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)"

RCCX=$(run_hook x-closure-writer "$(payload x-closure-writer 'closure round' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "x-closure-writer does not match the closure-writer carve-out" 2 "$RCCX"

# brief-drafter is allowed by exact subagent type, only while its
# agent file pins one tools: line, Read, Write, Edit, Bash. The prompt text
# (it names a worktree and a PR) changes nothing either way.
BD_LOG="$TMP/bd-dispatch.jsonl"
RC9A=$(run_hook brief-drafter-repo "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$BD_LOG")
assert_rc "chief + subagent_type brief-drafter (repo agent file) + ship-flow markers allowed" 0 "$RC9A"
assert_contains "brief-drafter dispatch is logged with its subagent type" '"subagent_type":"brief-drafter"' "$(cat "$BD_LOG" 2>/dev/null || true)"
assert_contains "brief-drafter dispatch log names the allowance" '"override":"brief-drafter-dispatch"' "$(cat "$BD_LOG" 2>/dev/null || true)"

RC9B=$(run_hook brief-drafter-gp "$(payload general-purpose 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-gp.jsonl")
assert_rc "general-purpose with the brief-drafter prompt still denied" 2 "$RC9B"
assert_contains "the deny message names brief-drafter as its own allowance" 'Drafting worker briefs is a separate allowance: dispatch with subagent_type: brief-drafter' "$(combined_output brief-drafter-gp)"
RC9C=$(run_hook brief-drafter-fork "$(payload fork 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-fork.jsonl")
assert_rc "fork with the brief-drafter prompt still denied" 2 "$RC9C"
RC9D=$(run_hook brief-drafter-x "$(payload x-brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-x.jsonl")
assert_rc "x-brief-drafter does not match the brief-drafter allowance" 2 "$RC9D"
assert_empty "a denied dispatch writes no brief-drafter log" "$(cat "$TMP/bd-gp.jsonl" "$TMP/bd-fork.jsonl" "$TMP/bd-x.jsonl" 2>/dev/null || true)"

agent_md brief-drafter 'Read, Write, Edit, Bash'
RC9E=$(run_tree tree-bd-pinned "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-pinned.jsonl")
assert_rc "brief-drafter whose agent file pins Read/Write/Edit/Bash allowed" 0 "$RC9E"

agent_md brief-drafter 'Read, Write, Edit, Bash, WebFetch, WebSearch'
RC9N=$(run_tree tree-bd-web "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-web.jsonl")
assert_rc "brief-drafter whose agent file pins Read/Write/Edit/Bash/WebFetch/WebSearch allowed" 0 "$RC9N"

agent_md brief-drafter 'Read, Write, Edit, Bash, Agent'
RC9F=$(run_tree tree-bd-wide "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-wide.jsonl")
assert_rc "brief-drafter whose agent file widens its tools loses the allowance" 2 "$RC9F"
assert_empty "a brief-drafter without the allowance is not logged" "$(cat "$TMP/bd-wide.jsonl" 2>/dev/null || true)"

rm -f "$FT/.claude/agents/brief-drafter.md"
RC9G=$(run_tree tree-bd-missing "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-missing.jsonl")
assert_rc "brief-drafter with no agent file gets no allowance" 2 "$RC9G"

printf -- '---\nname: brief-drafter\ntools: Read, Write, Edit, Bash\ntools: Read, Write, Edit, Bash, Agent\n---\n' > "$FT/.claude/agents/brief-drafter.md"
RC9H=$(run_tree tree-bd-two-tools "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-two.jsonl")
assert_rc "brief-drafter whose frontmatter repeats tools: gets no allowance" 2 "$RC9H"

# The widened line comes FIRST and the pinned line SECOND: only counting the
# tools: lines refuses it (a last-line-wins read would allow).
printf -- '---\nname: brief-drafter\ntools: Read, Write, Edit, Bash, Agent\ntools: Read, Write, Edit, Bash\n---\n' > "$FT/.claude/agents/brief-drafter.md"
RC9I=$(run_tree tree-bd-wide-first "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-wide-first.jsonl")
assert_rc "brief-drafter with a widened tools: line before the pinned one gets no allowance" 2 "$RC9I"

# The pinned line sits in the BODY, after the frontmatter closes.
printf -- '---\nname: brief-drafter\n---\n\ntools: Read, Write, Edit, Bash\n' > "$FT/.claude/agents/brief-drafter.md"
RC9J=$(run_tree tree-bd-body-tools "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-body.jsonl")
assert_rc "brief-drafter with the tools: line only in the body gets no allowance" 2 "$RC9J"

# No frontmatter at all. Line 1 is not the tools: line, so a scan that skips
# line 1 without checking it for --- still sees the pinned line on line 2.
printf -- '# brief-drafter\ntools: Read, Write, Edit, Bash\n\nbody\n' > "$FT/.claude/agents/brief-drafter.md"
RC9K=$(run_tree tree-bd-no-frontmatter "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-nofm.jsonl")
assert_rc "brief-drafter whose agent file has no frontmatter gets no allowance" 2 "$RC9K"
assert_empty "the refused agent-file shapes write no brief-drafter log" "$(cat "$TMP/bd-wide-first.jsonl" "$TMP/bd-body.jsonl" "$TMP/bd-nofm.jsonl" 2>/dev/null || true)"

# A subagent_type with a trailing newline is not the exact type: $(...) used to
# strip it and match. Pinned file in place, so only the newline separates the rows.
agent_md brief-drafter 'Read, Write, Edit, Bash'
RC9L=$(run_tree tree-bd-newline "$(jq -nc --arg p "$SHIP_FLOW_PROMPT" '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:"brief-drafter\n\n",description:"d",prompt:$p}}')" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-nl.jsonl")
assert_rc "brief-drafter with a trailing newline in its type is not the exact type" 2 "$RC9L"
assert_empty "a trailing-newline brief-drafter dispatch is not logged" "$(cat "$TMP/bd-nl.jsonl" 2>/dev/null || true)"
RC9M=$(run_hook explore-newline "$(jq -nc --arg p "$SHIP_FLOW_PROMPT" '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:"Explore\n",description:"d",prompt:$p}}')" HIMMEL_SESSION_ROLE=chief)
assert_rc "Explore with a trailing newline in its type is not the exact type" 2 "$RC9M"
rm -f "$FT/.claude/agents/brief-drafter.md"

RC8C=$(run_hook env-chief-worktree-propen "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "HIMMEL_SESSION_ROLE=chief + full ship-flow prompt refuses like console" 2 "$RC8C"

RC9=$(run_hook role-worker-wins "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=worker)
assert_rc "HIMMEL_SESSION_ROLE=worker + full ship-flow prompt: explicit non-chief wins" 0 "$RC9"

BASH_PAYLOAD='{"tool_name":"Bash","session_id":"sess-test","tool_input":{"command":"echo hi"}}'
RC10=$(run_hook non-agent-tool "$BASH_PAYLOAD" HIMMEL_SESSION_ROLE=chief)
assert_rc "non-Agent tool_name allowed" 0 "$RC10"

RC11=$(run_hook missing-transcript "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$MISSING_TRANSCRIPT")")
assert_rc "missing/unreadable transcript + no env marker + full ship-flow prompt fails open" 0 "$RC11"

printf '%s' 'not json at all' >"$TMP/in-malformed"
RC12=$(env HIMMEL_SESSION_ROLE=chief "$BASH_ABS" "$HOOK" <"$TMP/in-malformed" >"$TMP/out-malformed" 2>"$TMP/err-malformed"; echo $?)
assert_rc "malformed JSON on stdin allows" 0 "$RC12"

: >"$TMP/in-empty"
RC13=$(env HIMMEL_SESSION_ROLE=chief "$BASH_ABS" "$HOOK" <"$TMP/in-empty" >"$TMP/out-empty" 2>"$TMP/err-empty"; echo $?)
assert_rc "empty stdin allows" 0 "$RC13"

STUB_NOJQ_DIR="$TMP/stub-no-jq"
mkdir -p "$STUB_NOJQ_DIR"
STUB_PATH_NO_JQ=$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r _d; do
    [ -n "$_d" ] || continue
    [ -x "$_d/jq" ] || [ -x "$_d/jq.exe" ] || printf '%s\n' "$_d"
done | tr '\n' ':')
printf '%s' "$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT")" >"$TMP/in-nojq"
RC14=$(env HIMMEL_SESSION_ROLE=chief PATH="$STUB_PATH_NO_JQ" "$BASH_ABS" "$HOOK" <"$TMP/in-nojq" >"$TMP/out-nojq" 2>"$TMP/err-nojq"; echo $?)
assert_rc "jq absent allows (fail-open)" 0 "$RC14"

# Regression control: an early-exit reader fed via a pipe can
# inherit the writer's non-zero rc under pipefail; fed via redirect it cannot.
STUB_EARLY_EXIT="$TMP/stub-early-exit.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB_EARLY_EXIT"
chmod +x "$STUB_EARLY_EXIT"
BIG_PAYLOAD=$(printf '%4194304s' '' | tr ' ' x)
RC_PIPE_SHAPE=$(printf '%s' "$BIG_PAYLOAD" | "$BASH_ABS" "$STUB_EARLY_EXIT" >/dev/null 2>&1; echo $?)
if [ "$RC_PIPE_SHAPE" != 0 ]; then
    echo "ok   RED: pipe shape into an early-exit reader does not reliably return 0 (rc=$RC_PIPE_SHAPE)"
    pass=$((pass + 1))
else
    echo "FAIL RED: pipe shape unexpectedly returned rc=0 — payload too small to trip EPIPE on this runner"
    fail=$((fail + 1))
fi
printf '%s' "$BIG_PAYLOAD" >"$TMP/in-early-exit"
RC_REDIRECT_SHAPE=$("$BASH_ABS" "$STUB_EARLY_EXIT" <"$TMP/in-early-exit" >/dev/null 2>&1; echo $?)
assert_rc "GREEN: redirect shape into an early-exit reader returns the reader's own rc" 0 "$RC_REDIRECT_SHAPE"

echo "=== Overrides ==="

DENIED_JSON="$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT")"
OK_LOG="$TMP/ok-overrides.jsonl"
RC15=$(run_hook override-ok "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_OK=1 CHIEF_DISPATCH_LOG="$OK_LOG")
assert_rc "CHIEF_DISPATCH_OK=1 overrides an otherwise-denied payload" 0 "$RC15"
assert_contains "override audit log records CHIEF_DISPATCH_OK" '"override":"CHIEF_DISPATCH_OK"' "$(cat "$OK_LOG" 2>/dev/null || true)"

DISABLE_LOG="$TMP/disable-overrides.jsonl"
RC16=$(run_hook override-disable "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_DISABLE=1 CHIEF_DISPATCH_LOG="$DISABLE_LOG")
assert_rc "CHIEF_DISPATCH_DISABLE=1 overrides an otherwise-denied payload" 0 "$RC16"

CHIEF_LOG="$TMP/chief-overrides.jsonl"
RC17=$(run_hook override-chief-log "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_OK=1 CHIEF_DISPATCH_LOG="$CHIEF_LOG" )
assert_rc "override with CHIEF_DISPATCH_LOG set allows" 0 "$RC17"
assert_contains "CHIEF_DISPATCH_LOG wins over for the audit log" '"override":"CHIEF_DISPATCH_OK"' "$(cat "$CHIEF_LOG" 2>/dev/null || true)"

CHIEF_OK_LOG="$TMP/chief-ok-overrides.jsonl"
RC18=$(run_hook override-chief-ok "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_OK=1 CHIEF_DISPATCH_LOG="$CHIEF_OK_LOG")
assert_rc "CHIEF_DISPATCH_OK=1 overrides an otherwise-denied payload" 0 "$RC18"
assert_contains "override audit log records CHIEF_DISPATCH_OK" '"override":"CHIEF_DISPATCH_OK"' "$(cat "$CHIEF_OK_LOG" 2>/dev/null || true)"

RC19=$(run_hook override-chief-disable "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_DISABLE=1 CHIEF_DISPATCH_LOG="$TMP/chief-disable.jsonl")
assert_rc "CHIEF_DISPATCH_DISABLE=1 overrides an otherwise-denied payload" 0 "$RC19"

RC20=$(run_hook override-chief-ok-falsy "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_OK=0 CHIEF_DISPATCH_LOG="$TMP/chief-falsy.jsonl")
assert_rc "CHIEF_DISPATCH_OK=0 with stays denied" 2 "$RC20"

RC21=$(run_hook override-chief-disable-falsy "$DENIED_JSON" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_DISABLE=0 CHIEF_DISPATCH_LOG="$TMP/chief-disable-falsy.jsonl")
assert_rc "CHIEF_DISPATCH_DISABLE=0 with stays denied" 2 "$RC21"

echo "=== Transcript head bound ==="

# The chief launch turn sits on line 2, so a 1-line bound never reaches it.
LATE_TRANSCRIPT="$TMP/late-console.jsonl"
printf '%s\n' '{"type":"system","content":"boot"}' '{"type":"user","message":{"content":"Loaded handover: handovers/yotam/himmel/worker-chief.md — resume from there."}}' > "$LATE_TRANSCRIPT"
LATE_JSON="$(payload general-purpose 'ship it' "$SHIP_FLOW_PROMPT" "$LATE_TRANSCRIPT")"
RC18=$(run_hook bound-default "$LATE_JSON" -u HIMMEL_SESSION_ROLE)
assert_rc "default bound reaches a line-2 chief launch turn: refuses" 2 "$RC18"
RC19=$(run_hook bound-chief "$LATE_JSON" -u HIMMEL_SESSION_ROLE CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES=1)
assert_rc "CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES=1 stops before the launch turn: allows" 0 "$RC19"
RC20=$(run_hook bound-old "$LATE_JSON" -u HIMMEL_SESSION_ROLE CONSOLE_DISPATCH_TRANSCRIPT_HEAD_LINES=1) # old-term-ok
assert_rc "retired CONSOLE_DISPATCH_TRANSCRIPT_HEAD_LINES=1 is ignored: still refuses" 2 "$RC20" # old-term-ok

HOOK="$SCRIPT_DIR/guard-chief-dispatch.sh"
RCX1=$(run_hook real-judge-ro "$(payload judge-ro 'judge' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief)
assert_rc "the real judge-ro.md keeps the judge-ro carve-out" 0 "$RCX1"
RCX2=$(run_hook real-brief-drafter "$(payload brief-drafter 'draft briefs' "$SHIP_FLOW_PROMPT")" HIMMEL_SESSION_ROLE=chief CHIEF_DISPATCH_LOG="$TMP/bd-real.jsonl")
assert_rc "the real brief-drafter.md keeps the brief-drafter allowance" 0 "$RCX2"

BD_REAL="$SCRIPT_DIR/../../.claude/agents/brief-drafter.md"
BD_ALLOW_MARK="- Read-only \`git\` and \`gh\`"
BD_REFUSE_MARK='- Never open or edit a PR'

bd_bullet() {
    awk -v m="$2" 'index($0, m) == 1 { on = 1; print; next } on && !/^ / { on = 0 } on { print }' "$1" | tr '\n' ' ' | tr -s ' '
}

bd_cmds_ok() {
    local allow cmd
    allow=$(bd_bullet "$1" "$BD_ALLOW_MARK")
    [ -n "$allow" ] || return 1
    for cmd in 'git rev-parse' 'git log' 'git show' 'git diff' 'gh pr list' 'gh pr view'; do
        grepq "$allow" -F "$cmd" || return 1
    done
}

bd_verbs_ok() {
    local allow refuse verb
    allow=$(bd_bullet "$1" "$BD_ALLOW_MARK")
    refuse=$(bd_bullet "$1" "$BD_REFUSE_MARK")
    [ -n "$allow" ] && [ -n "$refuse" ] || return 1
    for verb in 'git commit' 'git push' 'git worktree' 'gh pr create' 'gh pr merge'; do
        grepq "$refuse" -F "$verb" || return 1
        grepq "$allow" -F "$verb"
        [ "$?" -eq 1 ] || return 1
    done
}

bd_flags_ok() {
    local allow flag
    allow=$(bd_bullet "$1" "$BD_ALLOW_MARK")
    [ -n "$allow" ] || return 1
    for flag in "no output-to-file flag (\`--output\`)" "no \`-c\` or \`--config-env\` config override" "no external diff or text-conversion program (\`--ext-diff\`, \`--textconv\`)" "for \`gh\` no \`--web\`" "\`--no-ext-diff\` and \`--no-textconv\`" "\`--no-show-signature\`" "an inline \`--format\` string with no \`%G\` signature placeholder"; do
        grepq "$allow" -F -- "$flag" || return 1
    done
}

bd_cmds_ok "$BD_REAL"; assert_rc "the real brief-drafter.md names its six read-only commands" 0 "$?"
bd_verbs_ok "$BD_REAL"; assert_rc "the real brief-drafter.md refuses the five write verbs and the allow-list names none" 0 "$?"
bd_flags_ok "$BD_REAL"; assert_rc "the real brief-drafter.md bars the output, config, external-program and web forms" 0 "$?"
assert_contains "the real brief-drafter.md keeps the PR-merge ban" 'merge-on-green.sh' "$(bd_bullet "$BD_REAL" "$BD_REFUSE_MARK")"
assert_contains "the real brief-drafter.md tells a refused dispatch to say so in the reply" 'say so in your reply' "$(bd_bullet "$BD_REAL" "$BD_REFUSE_MARK")"
BD_TOOLS=$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { exit } fm && /^tools:/' "$BD_REAL")
[ "$BD_TOOLS" = 'tools: Read, Write, Edit, Bash, WebFetch, WebSearch' ]; assert_rc "the real brief-drafter.md keeps its one tools: line exactly pinned" 0 "$?"

BD_SCRATCH="$TMP/bd-scratch.md"
bd_scratch() {
    sed "$1" "$BD_REAL" > "$BD_SCRATCH" && [ -s "$BD_SCRATCH" ] && { cmp -s "$BD_REAL" "$BD_SCRATCH"; [ "$?" -eq 1 ]; }
    assert_rc "control fixture differs from the real file: $1" 0 "$?"
}
bd_scratch 's/^\(- Read-only .*\)$/\1 git push/'
bd_verbs_ok "$BD_SCRATCH"; assert_rc "control: a write verb in the allow-list bullet is caught" 1 "$?"
bd_scratch 's/gh pr list/gh pr lst/'
bd_cmds_ok "$BD_SCRATCH"; assert_rc "control: a missing allowed command is caught" 1 "$?"
bd_scratch 's/gh pr merge/gh pr mrge/'
bd_verbs_ok "$BD_SCRATCH"; assert_rc "control: a write verb missing from the refusal bullet is caught" 1 "$?"
bd_scratch 's/--textconv/--textcnv/'
bd_flags_ok "$BD_SCRATCH"; assert_rc "control: a missing barred form is caught" 1 "$?"
bd_scratch 's/--no-show-signature/--no-show-sig/'
bd_flags_ok "$BD_SCRATCH"; assert_rc "control: a missing no-driver flag is caught" 1 "$?"
bd_scratch "s/an inline \`--format\` string with no \`%G\` signature placeholder/a format/"
bd_flags_ok "$BD_SCRATCH"; assert_rc "control: a missing signature-placeholder bar is caught" 1 "$?"

echo ""
echo "$((pass + fail)) checks, $pass passed, $fail failed"
if [ "$fail" -eq 0 ]; then
    echo "SUMMARY: All guard-chief-dispatch.sh cases passed."
    exit 0
else
    echo "SUMMARY: $fail case(s) failed."
    exit 1
fi
