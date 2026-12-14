#!/usr/bin/env bash
# guard-agent-model.sh — PreToolUse hook (matcher "Agent"): the judge and
# closure model recommendations. A `judge` dispatch (any judge* agent, old ids
# console-judge*) that names a model other than opus, a critic round sent as a
# judge agent, and a closure-writer or closure-critic that names a model other
# than sonnet are denied unless the prompt states a reason: a line of its own
# `REASON: <why>` or a legacy spelling (`ESCALATION: <why>`, a brief's
# `> **Reason:**`, `> **Tier:**` or `> **Effort exception:**` line). Decision
# 2074 turned these pins into recommendations; a Fable call that is off its
# route is caught by guard-subagent-model.sh's reason gate, not here.
#
# The reason rules (min_reason_chars, placeholder_reasons) live in
# scripts/lanes/routing-table.json reason_rules, the one home route.mjs reads
# too; the grammar here matches route.mjs readReason: lines inside a code fence
# are skipped, the first valid reason wins. A reason that rescues a would-be deny
# is echoed on stderr (`agent-model-reason: …`, exit 0) so the override is
# auditable.
#
# Allow prints NOTHING (no stdout, no stderr) unless a reason just rescued a
# deny or the JUDGE-BRIEF warn fired: zero context cost. A missing `model` is
# allowed here (guard-subagent-model.sh owns that refusal, so no deny text here
# may suggest omitting it). The judge tier is hardcoded to opus;
# test-guard-agent-model.sh asserts the frontmatter still says so.
#
# Workflow nudge, not a security fence (scripts/hooks/CLAUDE.md "Fail-open vs
# fail-closed"): fails OPEN on anything it cannot parse (missing jq, missing or
# malformed table, malformed or empty stdin, non-string fields), matching the
# sibling per-tool guards. The suite asserts the shipped table parses.
#
# DELTA JUDGE: a judge or judge-ro dispatch on model sonnet whose prompt carries
# a line of its own `DELTA-JUDGE: <head sha, 7 to 40 lowercase hex>` is allowed
# with no reason (stderr `agent-model-delta-judge: …`, exit 0), for the re-judge
# of a LATER push. Only sonnet is rescued. The guard sees a declaration, it
# cannot verify the delta class (the chief runs delta-class.sh;
# docs/handover/chief-sections/judge.md).
#
# Platform guard: jq only, no git/path work beyond the sibling table file; any
# POSIX bash 3.2+.
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a
# structured hookSpecificOutput.permissionDecision on stdout).
#
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0

table="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/../lanes/routing-table.json"
[ -r "$table" ] || exit 0

input=$(cat)

verdict=$(printf '%s' "$input" | jq -r --slurpfile tab "$table" '
    def s: if type == "string" then . else "" end;
    def clean: gsub("[\\p{Cc}]"; " ") | gsub("^\\s+|\\s+$"; "");
    def norm: ascii_downcase | gsub("[^a-z0-9]+"; " ") | gsub("^ +| +$"; "");
    def critic_line: test("^(CLOSURE-CHECK [A-Z][A-Z0-9]*-[0-9]+ (spec|plan) r[0-9]+ [0-9a-f]{12}[ \\t\\r]*$|Red-team this (design spec|implementation plan)\\.)");
    def critic_desc: test("\\bcritics?\\b|\\bclosure[ -](checks?|rounds?|critics?|r[0-9]+)\\b|\\b(spec|plan)[ -]closure\\b"; "i") and (test("\\bjudge\\b"; "i") | not);
    def unfenced:
        reduce (split("\n")[] | rtrimstr("\r")) as $line ({f: null, out: []};
            ($line | match("^[ \\t]*(?:>[ \\t]*)*").string) as $prefix
            | ($prefix | gsub("[ \\t]"; "") | length) as $depth
            | (if .f != null and $depth < .f.depth then .f = null else . end)
            | $line[($prefix | length):] as $content
            | ([$content | match("^(?:`{3,}|~{3,})").string] | .[0]) as $marker
            | if .f != null then
                .f.marker as $open
                | (if $depth == .f.depth and $marker != null and ($marker | startswith($open))
                    and ($content[($marker | length):] | test("^[ \\t]*$")) then .f = null else . end)
              elif $marker != null then .f = {depth: $depth, marker: $marker}
              else .out += [$line] end)
        | .out[];
    def reasons:
        unfenced
        | (capture("^[ \\t]*(?<k>> \\*\\*Reason:\\*\\*|REASON:|ESCALATION:)[ \\t]*(?<r>.*)$")
             | [(if .k == "ESCALATION:" then "ESCALATION" else "REASON" end), .r]),
          (capture("^> \\*\\*Tier:\\*\\* \\S+ — (?<r>.+?:\\s*\\S.*)$") | ["tier", .r]),
          (capture("^> \\*\\*Effort exception:\\*\\* (?<e>\\S+) — (?<r>.+)$") | ["effort", "effort \(.e): \(.r)"]);
    (($tab[0] // {}).reason_rules | if type == "object" then . else {} end) as $p
    | (($p.min_reason_chars | numbers) // 10) as $min
    | [$p.placeholder_reasons | arrays[] | strings | norm] as $ph
    | def problem:
        if test("<[^>]*>") then "template span"
        elif (norm as $n | $ph | any(. == $n)) then "placeholder"
        elif length < $min then "too short"
        elif ([ascii_downcase | match("[a-z]{3,}"; "g").string] | unique | length) < 2 then "fewer than two distinct words"
        else null end;
    (.tool_name | s) as $tool
    | (.tool_input | if type == "object" then . else {} end) as $ti
    | ($ti.model | s | ascii_downcase | clean) as $m
    | ($ti.subagent_type | s | ascii_downcase) as $t
    | [$ti.prompt | s | reasons | [.[0], (.[1] | clean)] | . + [(.[1] | problem)]] as $rs
    | ([$rs[] | select(.[2] == null)] | .[0]) as $good
    | (if ($rs | length) == 0 then "none" elif $good != null then "ok" else "weak" end) as $status
    | ($t | test("(^|:)(console-)?judge(-[a-z0-9-]+)?$")) as $isj
    | ($t | test("(^|:)closure-writer$")) as $isclw
    | ($t | test("(^|:)closure-critic$")) as $iscc
    | ($m | test("^(claude-)?sonnet(-[0-9][0-9a-z.-]*)?(\\[[^\\]]*\\])?$")) as $msonnet
    | ($m | test("^(claude-)?opus(-[0-9][0-9a-z.-]*)?(\\[[^\\]]*\\])?$")) as $mopus
    | ($ti.description | s) as $desc
    | ($isj and (([$ti.prompt | s | split("\n")[] | select(critic_line)] | length > 0)
       or ($desc | critic_desc))) as $iscrit
    | ($tool == "Agent" and $isj
       and ([$ti.prompt | s | split("\n")[] | select(test("^[ \\t]*JUDGE-BRIEF:[ \\t]*[0-9a-f]{16}[ \\t]*$"))] | length) == 0) as $jbwarn
    | ([$ti.prompt | s | split("\n")[] | capture("^[ \\t]*DELTA-JUDGE:[ \\t]*(?<r>[0-9a-f]{7,40})[ \\t]*$")? | .r]) as $dj
    | (if $tool != "Agent" then "allow"
       elif $iscrit then "critic"
       elif $m == "" then "allow"
       elif $isclw and ($msonnet | not) then "clw"
       elif $iscc and ($msonnet | not) then "cc"
       elif $isj and ($dj | length) > 0 and $msonnet then "delta"
       elif $isj and ($mopus | not) then "judge"
       else "allow" end) as $kind
    | if $kind == "allow" and ($jbwarn | not) then "allow"
      else [$kind, (if $jbwarn then "jb" else "-" end),
            (if $isj then "judge" else "-" end), $status,
            (if $m == "" then "-" else $m end), (if $t == "" then "-" else $t end),
            (if $status == "ok" then $good[0] else ($rs[0][2] // "-") end),
            (if $kind == "delta" then $dj[0] elif $status == "ok" then $good[1][0:200] else "-" end)] | join("\t") end' 2>/dev/null) || exit 0

IFS=$'\t' read -r kind jbflag _ status model atype source reason <<EOF
$verdict
EOF

jb_msg="agent-model-judge-brief-warn: a judge dispatch with no 'JUDGE-BRIEF: <nonce>' line. Generate the call with 'python3 scripts/handover/chief-kit/gen-judge-brief.py <spec.json> --dispatch-json' and pass its object unchanged as the Agent input (docs/handover/chief-sections/judge.md)."
jb_context() {
    [ "$jbflag" = "jb" ] || return 0
    jq -nc --arg ctx "$jb_msg" '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$ctx}}' 2>/dev/null
    return 0
}

case "$kind" in
    allow) jb_context; exit 0 ;;
    delta)
        printf 'agent-model-delta-judge: judge on %s allowed by a DELTA-JUDGE declaration for head %s\n' "$model" "$reason" >&2
        jb_context
        exit 0 ;;
    critic) what="a spec or plan critic round or closure check sent as a judge agent"
        remedy="A critic is not a judge dispatch: the recommendation is subagent_type: general-purpose with model: sonnet at high effort and a prompt that opens with 'ROUTE: critic-spec' (or 'ROUTE: critic-plan' for a plan critic), what minerva Stage 2 and Stage 4 say." ;;
    judge) what="a '${atype}' dispatch (the judge family: judge, judge-ro) with model '$model' off its frontmatter tier (opus)"
        remedy="The recommendation is model: opus (the judge's frontmatter tier): the first full judge of a PR and a delta that delta-class.sh prints as trust keep Opus. Only the re-judge of a LATER push whose delta-class.sh prints finding may use model: sonnet, with a line of its own 'DELTA-JUDGE: <head sha>' (7 to 40 lowercase hex; it rescues Sonnet only)." ;;
    clw) what="a closure-writer dispatch on '$model'"
        remedy="The recommendation is model: sonnet (operator decision 1613 R6)." ;;
    cc) what="a closure-critic dispatch on '$model'"
        remedy="The recommendation is model: sonnet at high effort (operator decision 1606)." ;;
    *) exit 0 ;;
esac

if [ "$status" = "ok" ]; then
    printf 'agent-model-reason: %s allowed by a %s reason: %s\n' "$what" "$source" "$reason" >&2
    jb_context
    exit 0
fi

lead="$what with no reason"
[ "$status" != "weak" ] || lead="$what with a reason that was not counted ($source)"
deny_msg="agent-model-deny: ${lead}. ${remedy} To dispatch anyway add a line of its own 'REASON: <why>' to the prompt with a real reason, not empty and not a placeholder such as 'test' or 'n/a'. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."

reason_json=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason_json='"agent-model-deny: model override denied without a REASON: line"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason_json"
printf '%s\n' "$deny_msg" >&2
exit 2
