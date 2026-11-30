#!/usr/bin/env bash
# guard-agent-model.sh — PreToolUse hook (matcher "Agent"): denies an Agent
# dispatch whose `model` matches a blocked pattern (today: Fable), and a
# `judge` dispatch (any judge* agent, old ids console-judge*) that overrides `model` off its frontmatter tier
# (opus), unless the dispatch prompt carries a line `ESCALATION: <reason>` with a
# real reason. Fable is no longer the judge default: Opus
# 5.5 high measured ~2.7x cheaper per verdict ($8.23 vs $21.94) at
# comparable wall time and no missed finding, yet an in-process Agent call passing
# `model: fable` silently overrides .claude/agents/judge.md's
# `model: opus` (chief O did it three times on 2026-09-29). Fable stays
# available as the CLAUDE.md escalation target for ONE hard call — the marker is
# that lane.
#
# The blocked model patterns, the minimum reason length and the placeholder
# reasons live in scripts/guardrails/agent-model-policy.json, NOT here: unblocking
# a future Fable is a one-line reviewed change to that file. A reason that is
# empty, shorter than min_reason_chars or a listed placeholder ("test", "n/a")
# does not count. A marker that DOES rescue a would-be deny is echoed on stderr
# (`agent-model-escalation: …`, exit 0) so the override is auditable; the reason
# also stays in the dispatch prompt.
#
# SONNET DEFAULT (a deny): a general-purpose or untyped dispatch (the types listed in
# default_sonnet_agent_types) whose `model` matches warn_model_patterns (today: Opus)
# is denied and steered to model: sonnet unless the prompt has a usable `TIER:` or
# `ESCALATION:` line.
#
# TIER WARN (never a deny): any other non-judge dispatch whose
# `model` matches warn_model_patterns in the policy file (today: Opus) and whose
# prompt has no `TIER: <reason>` line (same reason-quality test as ESCALATION)
# gets one additionalContext line naming the cheaper tier per helper kind
# (chief Opus general-purpose helpers rose from $14 to $41-eq/day). Exit 0, no
# permissionDecision. It fires for any session, not only a chief: the payload
# carries no role, and a worker's Opus helper is the same spend.
#
# OPUS HIGH DENY (operator decision 1777): a non-judge dispatch on an Opus model
# whose `effort` is high, xhigh or max and whose prompt has no usable
# `EFFORT: <reason>` or `ESCALATION: <reason>` line is denied, before the TIER
# branch, so a `TIER:` line alone no longer keeps Opus at high.
#
# EFFORT WARN (never a deny): any other Agent dispatch whose `effort` is
# high, xhigh or max and whose prompt has no `EFFORT: <reason>` line (same
# reason-quality test) gets one additionalContext line; it joins the TIER warn
# when both fire. An Opus dispatch with NO `effort` at all (it inherits the
# session's) warns too, unless the named agent's own `effort:` frontmatter is
# low or medium. A dispatch a deny, an ESCALATION rescue or a DELTA-JUDGE rescue
# already handles gets no effort warn. A non-string `effort` on a non-Opus
# dispatch warns on nothing, and so does an effort equal to the named agent's
# own `effort:` frontmatter (judge at high).
#
# Allow prints NOTHING (no stdout, no stderr) unless a marker just rescued a
# deny or a WARN above fired: zero context cost. A missing `model` is allowed here
# (guard-subagent-model.sh owns that refusal, so no deny text here may suggest omitting it). The judge tier is hardcoded to opus;
# test-guard-agent-model.sh asserts the frontmatter still says so, so a tier
# change there fails the suite here.
#
# Workflow nudge, not a security fence (scripts/hooks/CLAUDE.md "Fail-open vs
# fail-closed"): fails OPEN on anything it cannot parse (missing jq, missing or
# malformed policy file, an invalid policy regex, malformed or empty stdin,
# non-string fields), matching the sibling per-tool guards
# guard-worker-wakeup.sh / block-worker-askuserquestion.sh and the Agent watchdog
# auto-arm-on-subagent-cap.sh (exit 0 on an unparseable or non-Agent payload).
# The suite asserts the shipped policy file parses, so "fails open" cannot hide a
# broken policy.
#
# Bypass: the `ESCALATION: <reason>` prompt line is the per-dispatch bypass; it
# is a line of its own (a mid-sentence mention or an empty reason does not count).
#
# DELTA JUDGE: a judge or judge-ro dispatch on model sonnet whose
# prompt carries a line of its own `DELTA-JUDGE: <head sha, 7 to 40 lowercase hex>`
# is allowed with no ESCALATION line (stderr `agent-model-delta-judge: …`, exit 0),
# for the re-judge of a LATER push. Only sonnet is rescued: haiku and fable stay
# denied. The guard sees a declaration, it cannot verify the delta class (the chief
# runs delta-class.sh; docs/handover/chief-sections/judge.md).
#
# Platform guard: jq only, no git/path work beyond the sibling policy file; any
# POSIX bash 3.2+.
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a
# structured hookSpecificOutput.permissionDecision on stdout — same
# belt-and-braces idiom as guard-worker-wakeup.sh).
#
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0

policy="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/../guardrails/agent-model-policy.json"
[ -r "$policy" ] || exit 0

input=$(cat)

# The named agent's own `effort:` frontmatter (.claude/agents/<name>.md beside
# this hook): a dispatch passing that same effort is not an override, so no
# EFFORT warn. Only a plain [a-z0-9-] name is looked up (no path, no plugin ns).
agent_effort=""
agent_name=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type | strings' 2>/dev/null || true)  # swallow-ok: a failed read means no frontmatter lookup, so the warn still fires
case "$agent_name" in
    ''|*[!a-z0-9-]*) ;;
    *) agent_md="$(dirname "$0")/../../.claude/agents/$agent_name.md"
       [ -f "$agent_md" ] && [ -r "$agent_md" ] \
           && agent_effort=$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit } /^effort:/ { sub(/^effort:[ \t]*/, ""); v = $0 } END { print v }' "$agent_md") ;;
esac

# One line: kind <TAB> eflag <TAB> jbflag <TAB> isj <TAB> status <TAB> model <TAB> effort <TAB> reason.
# eflag: effort = the EFFORT warn applies, - = it does not. jbflag: jb = a judge
# dispatch with no JUDGE-BRIEF line, - = not. isj: judge = a judge agent type,
# - = any other. status: none = no
# ESCALATION line, weak = only unusable reasons, ok = a usable reason. Fields
# before the last are never empty (an empty model/effort is "-"; read collapses
# empty tabs). A plain allow is the single word "allow".
verdict=$(printf '%s' "$input" | jq -r --slurpfile pol "$policy" --arg fe "$agent_effort" '
    def s: if type == "string" then . else "" end;
    def clean: gsub("[\\p{Cc}]"; " ") | gsub("^ +| +$"; "");
    def norm: ascii_downcase | gsub("[^a-z0-9]+"; " ") | gsub("^ +| +$"; "");
    def critic_line: test("^(CLOSURE-CHECK [A-Z][A-Z0-9]*-[0-9]+ (spec|plan) r[0-9]+ [0-9a-f]{12}[ \\t\\r]*$|Red-team this (design spec|implementation plan)\\.)");
    def critic_desc: test("\\bcritics?\\b|\\bclosure[ -](checks?|rounds?|critics?|r[0-9]+)\\b|\\b(spec|plan)[ -]closure\\b"; "i") and (test("\\bjudge\\b"; "i") | not);
    (($pol[0] // {}) | if type == "object" then . else {} end) as $p
    | [$p.blocked_model_patterns | arrays[] | strings] as $pats
    | [$p.warn_model_patterns | arrays[] | strings] as $wpats
    | (($p.min_reason_chars | numbers) // 10) as $min
    | [$p.placeholder_reasons | arrays[] | strings | norm] as $ph
    | (.tool_name | s) as $tool
    | (.tool_input | if type == "object" then . else {} end) as $ti
    | ($ti.model | s | ascii_downcase | clean) as $m
    | ($ti.subagent_type | s | ascii_downcase) as $t
    | [$ti.prompt | s | split("\n")[] | capture("^[ \\t]*ESCALATION:[ \\t]*(?<r>.*)$")? | .r | clean] as $rs
    | [$rs[] | select(length >= $min and norm != "" and (norm as $n | $ph | any(. == $n) | not))] as $good
    | (if ($rs | length) == 0 then "none" elif ($good | length) > 0 then "ok" else "weak" end) as $status
    | (if $status == "ok" then $good[0] else ($rs[0] // "") end) as $reason
    | [$ti.prompt | s | split("\n")[] | capture("^[ \\t]*TIER:[ \\t]*(?<r>.*)$")? | .r | clean
       | select(length >= $min and norm != "" and (norm as $n | $ph | any(. == $n) | not))] as $tgood
    | ([$p.default_sonnet_agent_types | arrays[] | strings | ascii_downcase] | any(. == $t)) as $dflt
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
    | ($ti.effort | s | ascii_downcase | clean) as $e
    | [$ti.prompt | s | split("\n")[] | capture("^[ \\t]*EFFORT:[ \\t]*(?<r>.*)$")? | .r | clean
       | select(length >= $min and norm != "" and (norm as $n | $ph | any(. == $n) | not))] as $egood
    | ($tool == "Agent" and ($e | test("^(high|xhigh|max)$")) and ($egood | length) == 0
       and $e != ($fe | ascii_downcase | clean)) as $ewarn_hi
    | ($tool == "Agent" and (try ($wpats | any(. as $r | $m | test($r))) catch false) and ($isj | not) and $e == "" and ($egood | length) == 0
       and (($fe | ascii_downcase | clean) | test("^(low|medium)$") | not)) as $enone
    | ($ewarn_hi or $enone) as $ewarn
    | (if $tool != "Agent" then "allow"
       elif $iscrit then "critic"
       elif $m == "" then "allow"
       elif $isclw and ($msonnet | not) then "clwdeny"
       elif $iscc and ($msonnet | not) then (if $mopus and $status == "ok" then "ccrescue" else "ccdeny" end)
       elif ($pats | any(. as $r | $m | test($r))) then "blocked"
       elif ($t | test("(^|:)(console-)?judge(-[a-z0-9-]+)?$")) and ($dj | length) > 0
            and ($m | test("^(claude-)?sonnet(-[0-9][0-9a-z.-]*)?(\\[[^\\]]*\\])?$")) then "delta"
       elif ($t | test("(^|:)(console-)?judge(-[a-z0-9-]+)?$")) and ($m | test("^(claude-)?opus(-[0-9][0-9a-z.-]*)?(\\[[^\\]]*\\])?$") | not) then "judge"
       elif ($isj | not) and ($wpats | any(. as $r | $m | test($r))) and ($e | test("^(high|xhigh|max)$"))
            and ($egood | length) == 0 and $status != "ok" then "opushigh"
       elif ($t | test("(^|:)(console-)?judge(-[a-z0-9-]+)?$") | not) and ($tgood | length) == 0 and ($wpats | any(. as $r | $m | test($r))) then
            (if $dflt and $status == "ok" then "allow" elif $dflt then "tierdeny" else "warn" end)
       else "allow" end) as $kind
    | if $kind == "allow" and ($ewarn | not) and ($jbwarn | not) then "allow"
      else [$kind, (if $ewarn then "effort" else "-" end), (if $jbwarn then "jb" else "-" end),
            (if $isj then "judge" else "-" end), $status,
            (if $m == "" then "-" else $m end), (if $e == "" then "-" else $e end),
            (if $kind == "delta" then $dj[0] else $reason end)] | join("\t") end' 2>/dev/null) || exit 0

IFS=$'\t' read -r kind eflag jbflag isj status model effort reason <<EOF
$verdict
EOF

# JUDGE-BRIEF is declared generator provenance, not proof the generator ran: its
# absence only warns (no permissionDecision) and never rescues a deny.
jb_msg="agent-model-judge-brief-warn: a judge dispatch with no 'JUDGE-BRIEF: <nonce>' line. Generate the call with 'python3 scripts/handover/chief-kit/gen-judge-brief.py <spec.json> --dispatch-json' and pass its object unchanged as the Agent input (docs/handover/chief-sections/judge.md)."
jb_context() {
    [ "$jbflag" = "jb" ] || return 0
    jq -nc --arg ctx "$jb_msg" '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$ctx}}' 2>/dev/null
    return 0
}

if [ "$kind" = "warn" ] || [ "$kind" = "allow" ]; then
    # Warn only: additionalContext, NO permissionDecision (that would also skip a
    # permission prompt), exit 0. Allow stays silent for every other dispatch.
    warn_msg=""
    [ "$kind" = "warn" ] && warn_msg="agent-model-warn: a helper dispatch on '${model}' with no TIER: line. Name the cheapest tier that can do the job (CLAUDE.md: raise effort before tier): sonnet for workers.json drafting, wave prep, ticket audits and per-page docs reviews; haiku at medium effort for a specified edit list ending in a machine check. Opus only for the one hard call: re-dispatch on a cheaper model, or add a prompt line 'TIER: <reason>' with a real reason (docs/handover/running-a-chief.md, helper table)."
    [ "$jbflag" = "jb" ] && warn_msg="${warn_msg:+$warn_msg }$jb_msg"
    if [ "$eflag" = "effort" ] && [ "$effort" = "-" ]; then
        warn_msg="${warn_msg:+$warn_msg }agent-model-effort-warn: an Opus dispatch with no effort set takes the effort it inherits, which can be high. Set effort to medium on the call (raise effort only for the one hard call), or add a prompt line 'EFFORT: <reason>' with a real reason (docs/handover/running-a-chief.md, helper table)."
    elif [ "$eflag" = "effort" ]; then
        warn_msg="${warn_msg:+$warn_msg }agent-model-effort-warn: a dispatch at effort '${effort}' with no EFFORT: line. Each helper kind has a default effort (docs/handover/running-a-chief.md, helper table): drop the effort override, or add a prompt line 'EFFORT: <reason>' with a real reason."
    fi
    [ -n "$warn_msg" ] || exit 0
    jq -nc --arg ctx "$warn_msg" '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$ctx}}' 2>/dev/null
    exit 0
fi

if [ "$kind" = "ccrescue" ]; then
    printf 'agent-model-escalation: closure-critic on %s allowed by ESCALATION reason: %s\n' "$model" "$reason" >&2
    exit 0
fi

if [ "$kind" = "delta" ]; then
    printf 'agent-model-delta-judge: judge on %s allowed by a DELTA-JUDGE declaration for head %s\n' "$model" "$reason" >&2
    jb_context
    exit 0
fi

if [ "$kind" = "opushigh" ]; then
    deny_msg="agent-model-deny: a '${model}' dispatch at effort '${effort}' with no usable EFFORT: line. No helper runs on Opus at high effort by default (operator decision 1777): re-dispatch at effort medium (raise effort before tier, and tier only for the one hard call), or keep it and add a prompt line of its own 'EFFORT: <reason>' (or 'ESCALATION: <reason>') with a real reason, not empty and not a placeholder such as 'test' or 'n/a'. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."
elif [ "$kind" = "tierdeny" ]; then
    deny_msg="agent-model-deny: a '${model}' dispatch of a helper (general-purpose, untyped or a named Sonnet or Haiku helper) with no usable TIER: line. These helpers default to Sonnet 5.5: re-dispatch with model: sonnet (model: haiku for edit-runner and haiku-worker; raise effort before tier). For ONE genuinely hard call keep the model and add a prompt line 'TIER: <reason>' (or 'ESCALATION: <reason>') with a real reason (docs/handover/running-a-chief.md, helper table). Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."
elif [ "$kind" = "clwdeny" ]; then
    deny_msg="agent-model-deny: a closure-writer dispatch on '${model}'. The closure-writer is pinned to Sonnet (operator decision 1613 R6) and no marker rescues another model: re-dispatch with model: sonnet. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."
elif [ "$kind" = "ccdeny" ]; then
    if [ "$status" = "ok" ]; then
        ccwhy="whose ESCALATION: line is usable but cannot rescue it (the rescue is for an Opus model only, so another reason will not help)"
        ccadvice="re-dispatch with model: sonnet"
    else
        ccwhy="with no usable ESCALATION: line"
        ccadvice="re-dispatch with model: sonnet. For ONE genuinely hard call on Opus add a prompt line of its own 'ESCALATION: <reason>' with a real reason, not empty and not a placeholder such as 'test' or 'n/a'; no marker rescues haiku or fable here"
    fi
    deny_msg="agent-model-deny: a closure-critic dispatch on '${model}' ${ccwhy}. The closure-critic runs on Sonnet at high effort (operator decision 1606): ${ccadvice}. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."
else
    case "$kind" in
        critic) what="a spec or plan critic round or closure check sent as a judge agent" ;;
        blocked) what="model '$model' (blocked by scripts/guardrails/agent-model-policy.json)" ;;
        judge) what="a judge model override '$model' off its frontmatter tier (opus)" ;;
        *) exit 0 ;;
    esac

    if [ "$status" = "ok" ]; then
        printf 'agent-model-escalation: %s allowed by ESCALATION reason: %s\n' "$what" "$reason" >&2
        jb_context
        exit 0
    fi

    if [ "$status" = "weak" ]; then
        lead="${what} with an ESCALATION reason that is empty, a placeholder or too short (min_reason_chars / placeholder_reasons in the policy file)"
    else
        lead="${what} without an escalation marker"
    fi
    if [ "$kind" = "critic" ]; then
        deny_msg="agent-model-deny: ${lead}. A critic is not a judge dispatch (a judge is the Opus verdict agent, and operator decision 1606 moved critic rounds and closure checks off Opus): re-dispatch it as subagent_type: general-purpose with model: sonnet at high effort and a prompt line 'EFFORT: <reason>' (what minerva Stage 2 and Stage 4 say). If this really is a judge verdict and not a critic, add a prompt line of its own 'ESCALATION: <reason>' with a real reason, not empty and not a placeholder such as 'test' or 'n/a'. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model."
    else
        escalate="or for ONE genuinely hard call add a prompt line 'ESCALATION: <reason>' with a real reason and re-dispatch"
        if [ "$isj" = "judge" ]; then
            remedy="Re-dispatch with model: opus (the judge's frontmatter tier): the first full judge of a PR and a delta that delta-class.sh prints as trust keep Opus. Only the re-judge of a LATER push whose delta-class.sh prints finding may use model: sonnet, with a line of its own 'DELTA-JUDGE: <head sha>' (7 to 40 lowercase hex; it rescues Sonnet only, never haiku or fable)"
        elif [ "$kind" = "blocked" ]; then
            remedy="Re-dispatch with an explicit permitted model (model: opus, model: sonnet or model: haiku), or keep model: fable for the one hard call (general-purpose, high effort) by adding a line of its own 'ESCALATION: <reason>' to the prompt, a real reason, not empty and not a placeholder such as 'test' or 'n/a'"
            escalate="the marker is the only way to keep a blocked model"
        else
            remedy="Re-dispatch with an explicit permitted model (model: opus, model: sonnet or model: haiku)"
        fi
        deny_msg="agent-model-deny: ${lead} — Fable is retired as the judge default (Opus 5.5 high measured ~2.7x cheaper per verdict, \$8.23 vs \$21.94, with no missed finding). ${remedy}; ${escalate}. Never leave the model out: guard-subagent-model.sh denies a dispatch with no model. A judge call from 'gen-judge-brief.py <spec> --dispatch-json' passes both guards. To unblock a model for good, edit scripts/guardrails/agent-model-policy.json."
    fi
fi

reason_json=$(printf '%s' "$deny_msg" | jq -Rs . 2>/dev/null) \
    || reason_json='"agent-model-deny: model override denied without a usable ESCALATION: marker"'
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason_json"
printf '%s\n' "$deny_msg" >&2
exit 2
