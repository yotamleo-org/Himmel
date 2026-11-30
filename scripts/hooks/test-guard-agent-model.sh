#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-agent-model.sh: an Agent
# dispatch that overrides model to Fable without an `ESCALATION: <reason>` prompt
# line is denied, and so is a judge model override off its frontmatter
# tier (opus) without the marker.
# Covers: fable / claude-fable-5-1 -> deny; same WITH marker -> allow; empty marker
# -> deny; opus/sonnet/haiku and no model -> allow; judge sonnet -> deny,
# opus -> allow, no model -> allow, marked sonnet -> allow; other tool -> allow;
# malformed/empty stdin -> allow (fail-open); allow path prints nothing. A
# placeholder / too-short ESCALATION reason -> deny; a marked override echoes its
# reason on stderr; the blocked-model list is data in
# scripts/guardrails/agent-model-policy.json (listed -> deny, removed -> allow,
# broken policy -> allow).
#
# bash 3.2-safe. Platform guard: jq checks only, no git/path work.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-agent-model.sh"
JUDGE="$HOOKS/../../.claude/agents/judge-ro.md"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

# agent <subagent_type> <model> <prompt> — build an Agent payload via jq so the
# prompt's newlines are real JSON escapes; an empty type/model is left out.
agent() {
    jq -cn --arg t "$1" --arg m "$2" --arg p "$3" \
        '{tool_name:"Agent",tool_input:({description:"d",prompt:$p}
          + (if $t != "" then {subagent_type:$t} else {} end)
          + (if $m != "" then {model:$m} else {} end))}'
}

# check <label> <block|allow> <json>
check() {
    local label="$1" expect="$2" json="$3" rc got
    printf '%s' "$json" | bash "$HOOK" >/dev/null 2>&1
    rc=$?
    case "$rc" in 0) got=allow ;; 2) got=block ;; *) got="?(rc=$rc)" ;; esac
    if [ "$got" = "$expect" ]; then ok "$label"; else bad "$label - expected $expect got $got"; fi
}

# silent <label> <json> — the allow path must exit 0 and add zero stdout AND stderr.
silent() {
    local out rc
    out="$(printf '%s' "$2" | bash "$HOOK" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1 - expected exit 0 and no output, got rc=$rc: $out"; fi
}

MARK=$'do the review\nESCALATION: one hard call, needs taste'
EMPTY=$'do the review\nESCALATION:   \nnext line'
JBL='JUDGE-BRIEF: 0123456789abcdef'
JBX="x"$'\n'"$JBL"

echo "== fable model override =="
check "model fable, no marker -> deny" block "$(agent general-purpose fable 'do the review')"
check "model claude-fable-5-1, no marker -> deny" block "$(agent general-purpose claude-fable-5-1 'do the review')"
check "model Fable (case) -> deny" block "$(agent '' Fable 'do the review')"
check "model fable, marker -> allow" allow "$(agent general-purpose fable "$MARK")"
check "model claude-fable-5-1, marker -> allow" allow "$(agent general-purpose claude-fable-5-1 "$MARK")"
check "model fable[1m] (suffixed alias) -> deny" block "$(agent general-purpose 'fable[1m]' 'do the review')"
check "model fablet (not a Fable alias) -> allow" allow "$(agent general-purpose fablet 'do the review')"
check "model claude-fablet (not a Fable alias) -> allow" allow "$(agent general-purpose claude-fablet 'do the review')"
check "model fable, empty marker -> deny" block "$(agent general-purpose fable "$EMPTY")"
check "model fable, marker mid-line (not a line) -> deny" block \
    "$(agent general-purpose fable 'please note ESCALATION: x is fine')"
out="$(agent general-purpose fable 'x' | bash "$HOOK" 2>/dev/null)"
reason="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$reason" in
    *"ESCALATION:"*) ok "deny reason names the marker" ;;
    *) bad "deny reason missing the marker - got: $reason" ;;
esac
if [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = "deny" ]; then
    ok "permissionDecision is deny"
else
    bad "permissionDecision not deny - got: $out"
fi

echo "== other tiers / no model -> allow, zero output =="
check "model opus on a named Sonnet helper, no TIER line -> deny" block "$(agent ticket-auditor opus 'x')"
check "model opus on Explore, no TIER line -> allow (warn only)" allow "$(agent Explore opus 'x')"
check "model sonnet -> allow" allow "$(agent general-purpose sonnet 'x')"
check "model haiku -> allow" allow "$(agent general-purpose haiku 'x')"
check "no model -> allow" allow "$(agent general-purpose '' 'x')"
silent "model sonnet -> no output" "$(agent general-purpose sonnet 'x')"
silent "no model -> no output" "$(agent general-purpose '' 'x')"

echo "== Opus dispatch of any non-judge agent with no TIER line -> warn only (exit 0 + additionalContext) =="
# warn <label> <json>: exit 0, additionalContext names the TIER line, and NO permissionDecision.
warn() {
    local o rc ctx pd
    o="$(printf '%s' "$2" | bash "$HOOK" 2>/dev/null)"; rc=$?
    ctx="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)"
    pd="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
    if [ "$rc" = 0 ] && [ -z "$pd" ] && case "$ctx" in *"TIER: <reason>"*) true ;; *) false ;; esac; then
        ok "$1"
    else
        bad "$1 - rc=$rc permissionDecision='$pd' ctx='$ctx'"
    fi
}
TIERMARK=$'do the audit\nTIER: one verdict-grade call, needs Opus'
check "general-purpose + opus, no TIER line -> deny (default is sonnet)" block "$(agent general-purpose opus 'x')"
check "general-purpose + claude-opus-5-5 -> deny" block "$(agent general-purpose claude-opus-5-5 'x')"
check "general-purpose + opus[1m] (suffixed alias) -> deny" block "$(agent general-purpose 'opus[1m]' 'x')"
check "untyped dispatch + opus -> deny (defaults to general-purpose)" block "$(agent '' opus 'x')"
check "general-purpose + opus + placeholder TIER reason -> deny" block "$(agent general-purpose opus $'x\nTIER: n/a')"
check "claude catch-all agent + opus, no TIER line -> deny" block "$(agent claude opus 'x')"
check "claude catch-all agent + opus + TIER reason -> allow" allow "$(agent claude opus "$TIERMARK")"
check "general-purpose + opus + TIER reason -> allow" allow "$(agent general-purpose opus "$TIERMARK")"
check "general-purpose + opus + ESCALATION reason -> allow" allow "$(agent general-purpose opus "$MARK")"
silent "general-purpose + opus + TIER reason + effort medium -> no output" "$(agent general-purpose opus "$TIERMARK" | jq -c '.tool_input.effort = "medium"')"
silent "general-purpose + opus + ESCALATION reason + effort medium -> no output" "$(agent general-purpose opus "$MARK" | jq -c '.tool_input.effort = "medium"')"
tdeny="$(agent general-purpose opus 'x' | bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$tdeny" in
    *"model: sonnet"*"TIER: <reason>"*) ok "tier deny names sonnet and the TIER line" ;;
    *) bad "tier deny does not name sonnet and the TIER line - got: $tdeny" ;;
esac
silent "general-purpose + sonnet -> no output" "$(agent general-purpose sonnet 'x')"
silent "general-purpose + haiku -> no output" "$(agent general-purpose haiku 'x')"
warn "Explore + opus -> warn (any non-judge agent type)" "$(agent Explore opus 'x')"
for h in brief-drafter ticket-auditor page-reviewer comment-sicko edit-runner haiku-worker; do
    check "$h + opus, no TIER line -> deny" block "$(agent $h opus 'x')"
    check "$h + claude-opus-5-5, placeholder TIER -> deny" block "$(agent $h claude-opus-5-5 $'x\nTIER: n/a')"
    check "$h + opus + TIER reason -> allow" allow "$(agent $h opus "$TIERMARK")"
done
silent "brief-drafter + opus + TIER reason -> no output" "$(agent brief-drafter opus "$TIERMARK")"
silent "brief-drafter + sonnet -> no output" "$(agent brief-drafter sonnet 'x')"
silent "judge + opus + JUDGE-BRIEF -> no output (its own tier)" "$(agent judge opus "$JBX")"
silent "judge-ro + opus + JUDGE-BRIEF -> no output (its own tier)" "$(agent judge-ro opus "$JBX")"
silent "general-purpose + opus-sonnet (opus-prefixed, not Opus) -> no output" "$(agent general-purpose opus-sonnet 'x')"
silent "general-purpose + opusfake -> no output" "$(agent general-purpose opusfake 'x')"
check "general-purpose + fable, no marker -> still denied" block "$(agent general-purpose fable 'x')"

echo "== effort high or above with no EFFORT line -> warn only (exit 0 + additionalContext) =="
# agent_e <subagent_type> <model> <effort> <prompt> — agent() plus an effort key.
agent_e() { agent "$1" "$2" "$4" | jq -c --arg e "$3" '.tool_input.effort = $e'; }
# ewarn <label> <json> [extra-needle]: exit 0, no permissionDecision,
# additionalContext names the EFFORT line (and the extra needle when given).
ewarn() {
    local o rc ctx pd
    o="$(printf '%s' "$2" | bash "$HOOK" 2>/dev/null)"; rc=$?
    ctx="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)"
    pd="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
    if [ "$rc" = 0 ] && [ -z "$pd" ] && case "$ctx" in *"EFFORT: <reason>"*"${3:-}"*|*"${3:-}"*"EFFORT: <reason>"*) true ;; *) false ;; esac; then
        ok "$1"
    else
        bad "$1 - rc=$rc permissionDecision='$pd' ctx='$ctx'"
    fi
}
EFFMARK=$'do the audit\nEFFORT: cross-file trust-path verdict'
ewarn "sonnet + effort high, no EFFORT line -> warn" "$(agent_e general-purpose sonnet high 'x')"
ewarn "effort xhigh -> warn" "$(agent_e general-purpose sonnet xhigh 'x')"
ewarn "effort max -> warn" "$(agent_e general-purpose sonnet max 'x')"
ewarn "effort HIGH (case) -> warn" "$(agent_e general-purpose sonnet HIGH 'x')"
ewarn "no model + effort high -> warn" "$(agent_e general-purpose '' high 'x')"
ewarn "judge + effort max (frontmatter says high) -> warn" "$(agent_e judge '' max 'x')"
ewarn "judge-ro + effort max (frontmatter says high) -> warn" "$(agent_e judge-ro '' max 'x')"
ewarn "comment-sicko + effort high (frontmatter says medium) -> warn" "$(agent_e comment-sicko '' high 'x')"
ewarn "path-shaped agent name + effort high -> warn (no frontmatter lookup)" "$(agent_e ../agents/judge '' high 'x')"
ewarn "Opus + TIER rescue + no effort at all -> warn (it inherits the session effort)" "$(agent general-purpose opus "$TIERMARK")" "inherits"
ewarn "Explore + Opus + no effort -> warn" "$(agent Explore opus 'x')" "inherits"
silent "Opus + TIER rescue + effort medium -> no output" "$(agent_e general-purpose opus medium "$TIERMARK")"
silent "Opus + TIER rescue + no effort + EFFORT reason -> no output" "$(agent general-purpose opus "$TIERMARK"$'\nEFFORT: cross-file trust-path verdict')"
silent "Sonnet + no effort -> no output (only Opus warns on a missing effort)" "$(agent general-purpose sonnet 'x')"
silent "brief-drafter + Opus + TIER rescue + no effort -> no output (its frontmatter effort is medium)" "$(agent brief-drafter opus "$TIERMARK")"
silent "judge + effort high (its own frontmatter effort) -> no output" "$(agent_e judge '' high "$JBX")"
silent "judge-ro + opus + effort high (its own frontmatter effort) -> no output" "$(agent_e judge-ro opus high "$JBX")"
ewarn "effort high + placeholder EFFORT reason -> warn" "$(agent_e general-purpose sonnet high $'x\nEFFORT: n/a')"
ewarn "effort high + TIER line only (not an EFFORT line) -> warn" "$(agent_e general-purpose sonnet high "$TIERMARK")"
check "opus brief-drafter + effort high, no lines -> deny" block "$(agent_e brief-drafter opus high 'x')"
check "opus brief-drafter + effort high + EFFORT reason, no TIER -> deny" block "$(agent_e brief-drafter opus high "$EFFMARK")"
check "opus general-purpose + effort high, no TIER line -> deny" block "$(agent_e general-purpose opus high 'x')"
check "opus ticket-auditor + effort high + EFFORT reason, no TIER line -> deny" block "$(agent_e ticket-auditor opus high "$EFFMARK")"
TIEREFF=$'do the audit\nTIER: one verdict-grade call, needs Opus\nEFFORT: cross-file trust-path verdict'
check "opus Explore + TIER + effort high, no EFFORT line -> deny" block "$(agent_e Explore opus high "$TIERMARK")"
check "opus general-purpose + TIER + effort xhigh, no EFFORT line -> deny" block "$(agent_e general-purpose opus xhigh "$TIERMARK")"
check "opus general-purpose + TIER + effort max, no EFFORT line -> deny" block "$(agent_e general-purpose claude-opus-5-5 max "$TIERMARK")"
check "opus Explore + TIER + effort high + placeholder EFFORT -> deny" block "$(agent_e Explore opus high $'x\nTIER: one verdict-grade call\nEFFORT: n/a')"
check "opus Explore + TIER + effort high + EFFORT reason -> allow" allow "$(agent_e Explore opus high "$TIEREFF")"
check "opus Explore + TIER + effort medium -> allow" allow "$(agent_e Explore opus medium "$TIERMARK")"
check "opus Explore + effort high + ESCALATION reason -> allow" allow "$(agent_e Explore opus high "$MARK")"
check "sonnet Explore + effort high, no EFFORT line -> allow (warn only)" allow "$(agent_e Explore sonnet high 'x')"
dh="$(agent_e Explore opus high "$TIERMARK" | bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$dh" in
    *"medium"*"EFFORT: <reason>"*) ok "opus-high deny names the EFFORT line and medium" ;;
    *) bad "opus-high deny does not name the EFFORT line and medium - got: $dh" ;;
esac
silent "effort high + EFFORT reason -> no output" "$(agent_e general-purpose sonnet high "$EFFMARK")"
silent "effort medium -> no output" "$(agent_e general-purpose sonnet medium 'x')"
silent "effort low -> no output" "$(agent_e general-purpose haiku low 'x')"
silent "effort highest (not a level) -> no output" "$(agent_e general-purpose sonnet highest 'x')"
silent "non-string effort -> no output" '{"tool_name":"Agent","tool_input":{"model":"sonnet","effort":7,"prompt":"x"}}'
silent "effort high on a non-Agent tool -> no output" '{"tool_name":"Write","tool_input":{"effort":"high"}}'
check "fable + effort high, no marker -> still denied" block "$(agent_e general-purpose fable high 'x')"
check "judge + sonnet + effort high, no marker -> still denied" block "$(agent_e judge sonnet high 'x')"
check "fable + effort high + ESCALATION -> allow (the reason is stated)" allow "$(agent_e general-purpose fable high "$MARK")"

echo "== the helper tier table agrees with the agent frontmatter (model + effort) =="
# table_check <doc> <agents_dir>: the `| Helper kind | Agent | Model | Effort |`
# table in <doc> names a model and a valid effort per row; every agent it names
# has <agents_dir>/<name>.md whose frontmatter model/effort match, and only the
# fable row may name general-purpose; every agent definition in <agents_dir> has a row.
table_check() {
    awk -v dir="$2" '
        function trim(s) { gsub(/[` \t]/, "", s); return s }
        function fm(file, key,   line, n, v) {
            n = 0; v = ""
            while ((getline line < file) > 0) {
                if (line == "---") { if (++n == 2) break; continue }
                if (n == 1 && index(line, key ": ") == 1) v = substr(line, length(key) + 3)
            }
            close(file); return v
        }
        /^\| Helper kind \| Agent \| Model \| Effort \|$/ { intable = 1; seen = 1; next }
        intable && /^\|---/ { next }
        intable && !/^\|/ { intable = 0 }
        intable {
            split($0, c, "|"); model = trim(c[4]); effort = trim(c[5])
            if (model == "") { print "row with no model: " $0; err = 1 }
            if (effort !~ /^(low|medium|high|xhigh|max)$/) { print "row with no valid effort: " $0; err = 1 }
            n = split(trim(c[3]), names, ",")
            for (i = 1; i <= n; i++) {
                a = names[i]
                if (a == "general-purpose") { if (model != "fable") { print "row names general-purpose, not an agent definition: " $0; err = 1 }; continue }
                named[a] = 1; f = dir "/" a ".md"
                if ((getline probe < f) <= 0) { print "row names agent " a " with no " f; err = 1; continue }
                close(f)
                if (fm(f, "model") != model) { print a ": frontmatter model " fm(f, "model") " vs table " model; err = 1 }
                if (fm(f, "effort") != effort) { print a ": frontmatter effort " fm(f, "effort") " vs table " effort; err = 1 }
            }
        }
        END {
            if (!seen) { print "no Helper kind | Agent | Model | Effort table"; exit 1 }
            cmd = "ls \"" dir "\""
            while ((cmd | getline f) > 0) if (f ~ /\.md$/) { a = f; sub(/\.md$/, "", a); if (!(a in named)) { print "agent " a " has no table row"; err = 1 } }
            close(cmd); exit err
        }' "$1"
}
CHIEF_DOC="$HOOKS/../../docs/handover/running-a-chief.md"
AGENTS="$HOOKS/../../.claude/agents"
if tc_out="$(table_check "$CHIEF_DOC" "$AGENTS")"; then
    ok "running-a-chief.md helper table matches .claude/agents frontmatter"
else
    bad "helper table vs frontmatter: $tc_out"
fi
TC="$(mktemp -d -t guard-agent-model-tc.XXXXXX)" || { echo "failed to create temporary directory" >&2; exit 1; }
trap 'rm -rf "$TC" "$TC.chief-gp.md"' EXIT
tc_setup_fail() { echo "table_check fixture setup failed: $1" >&2; exit 1; }
cp "$AGENTS"/*.md "$TC/" || tc_setup_fail "copy agents"
sed 's/^effort: .*/effort: low/' "$AGENTS/judge.md" > "$TC/judge.md" || tc_setup_fail "write judge effort low"
grep -q '^effort: low$' "$TC/judge.md" || tc_setup_fail "judge effort low not written"
if table_check "$CHIEF_DOC" "$TC" >/dev/null; then
    bad "fixture with a mismatched judge effort passes table_check"
else
    ok "fixture with a mismatched judge effort fails table_check"
fi
cp "$AGENTS/judge.md" "$TC/judge.md" || tc_setup_fail "restore judge"
table_check "$CHIEF_DOC" "$TC" >/dev/null || tc_setup_fail "restored fixture does not pass table_check"
printf -- '---\nname: unlisted\nmodel: sonnet\neffort: medium\n---\n' > "$TC/unlisted.md" || tc_setup_fail "write unlisted agent"
if table_check "$CHIEF_DOC" "$TC" >/dev/null; then
    bad "fixture with an agent definition missing from the table passes table_check"
else
    ok "fixture with an agent definition missing from the table fails table_check"
fi
rm -f "$TC/unlisted.md" || tc_setup_fail "remove unlisted agent"
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansions
sed 's/^| Worker-brief or `workers.json` drafting, wave prep | `brief-drafter` |/| Worker-brief or `workers.json` drafting, wave prep | `general-purpose` |/' "$CHIEF_DOC" > "$TC.chief-gp.md" || tc_setup_fail "write general-purpose row doc"
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansions
grep -q '^| Worker-brief or `workers.json` drafting, wave prep | `general-purpose` | `sonnet` |' "$TC.chief-gp.md" || tc_setup_fail "general-purpose sonnet row not written"
rm -f "$TC/brief-drafter.md" || tc_setup_fail "remove brief-drafter agent"
if gp_out="$(table_check "$TC.chief-gp.md" "$TC")"; then
    bad "fixture with a non-fable general-purpose row passes table_check"
elif [ "$gp_out" = "row names general-purpose, not an agent definition: | Worker-brief or \`workers.json\` drafting, wave prep | \`general-purpose\` | \`sonnet\` | \`medium\` |" ]; then
    ok "fixture with a non-fable general-purpose row fails table_check"
else
    bad "non-fable general-purpose row fixture failed for another reason: $gp_out"
fi

echo "== judge override off its frontmatter tier (opus) =="
if grep -q '^model: opus$' "$JUDGE"; then
    ok "judge-ro frontmatter is still model: opus"
else
    bad "judge-ro frontmatter no longer model: opus - update the hook's tier"
fi
check "judge + sonnet -> deny" block "$(agent judge sonnet 'x')"
check "judge + haiku -> deny" block "$(agent judge haiku 'x')"
check "judge + fable -> deny" block "$(agent judge fable 'x')"
check "judge + opus -> allow" allow "$(agent judge opus 'x')"
check "judge + claude-opus-5-5 -> allow" allow "$(agent judge claude-opus-5-5 'x')"
check "judge + opus[1m] (suffixed alias) -> allow" allow "$(agent judge 'opus[1m]' 'x')"
check "judge + claude-opus-4-1-20250805 -> allow" allow "$(agent judge claude-opus-4-1-20250805 'x')"
check "judge + opus-sonnet (opus-prefixed, not Opus) -> deny" block "$(agent judge opus-sonnet 'x')"
check "judge + opusfake -> deny" block "$(agent judge opusfake 'x')"
check "judge + no model -> allow" allow "$(agent judge '' 'x')"
check "judge + sonnet + marker -> allow" allow "$(agent judge sonnet "$MARK")"
check "plugin-namespaced judge + sonnet -> deny" block "$(agent himmel-ops:judge sonnet 'x')"
check "judge-ro + sonnet -> deny" block "$(agent judge-ro sonnet 'x')"
check "judge-ro + haiku -> deny" block "$(agent judge-ro haiku 'x')"
check "judge-ro + opus -> allow" allow "$(agent judge-ro opus 'x')"
check "judge-ro + claude-opus-5-5 -> allow" allow "$(agent judge-ro claude-opus-5-5 'x')"
check "judge-ro + no model -> allow" allow "$(agent judge-ro '' 'x')"
check "judge-ro + sonnet + marker -> allow" allow "$(agent judge-ro sonnet "$MARK")"
check "plugin-namespaced judge-ro + sonnet -> deny" block "$(agent himmel-ops:judge-ro sonnet 'x')"
check "judge-<future> + sonnet -> deny (any judge-* agent)" block "$(agent judge-future sonnet 'x')"
check "judgement + sonnet -> allow (not a judge agent)" allow "$(agent judgement sonnet 'x')"
if grep -q '^model: opus$' "$HOOKS/../../.claude/agents/judge.md"; then
    ok "judge frontmatter is still model: opus"
else
    bad "judge frontmatter no longer model: opus - update the hook's tier"
fi
check "judge + sonnet -> deny" block "$(agent judge sonnet 'x')"
check "judge + opus -> allow" allow "$(agent judge opus 'x')"
check "judge-ro + sonnet -> deny" block "$(agent judge-ro sonnet 'x')"
check "judge-ro + claude-opus-5-5 -> allow" allow "$(agent judge-ro claude-opus-5-5 'x')"
check "judge-ro + sonnet + marker -> allow" allow "$(agent judge-ro sonnet "$MARK")"
check "plugin-namespaced judge-ro + sonnet -> deny" block "$(agent himmel-ops:judge-ro sonnet 'x')"
check "x-judge-ro + sonnet -> allow (not a judge agent)" allow "$(agent x-judge-ro sonnet 'x')"
check "judgement + sonnet -> allow (not a judge agent)" allow "$(agent judgement sonnet 'x')"
check "other agent + sonnet -> allow" allow "$(agent Explore sonnet 'x')"

echo "== a declared delta judge may run on Sonnet (HIMMEL-7637) =="
# The marker is one prompt line `DELTA-JUDGE: <head sha>`; only a judge dispatch
# on sonnet is rescued by it. The guard sees a declaration, not the delta class.
DM=$'re-judge the later push\nDELTA-JUDGE: 0123abcd'
DM40=$'re-judge the later push\nDELTA-JUDGE: 2f3d9f2eaac380825975e21b932e576bf9d32c7b'
check "judge + sonnet + delta marker -> allow" allow "$(agent judge sonnet "$DM")"
check "judge-ro + sonnet + delta marker -> allow" allow "$(agent judge-ro sonnet "$DM")"
check "judge + claude-sonnet-5-5 + 40-hex marker -> allow" allow "$(agent judge claude-sonnet-5-5 "$DM40")"
check "judge + sonnet[1m] (suffixed alias) + delta marker -> allow" allow "$(agent judge 'sonnet[1m]' "$DM")"
check "plugin-namespaced judge + sonnet + delta marker -> allow" allow "$(agent himmel-ops:judge sonnet "$DM")"
check "judge + sonnet, no marker -> deny" block "$(agent judge sonnet 're-judge the later push')"
check "judge + haiku + delta marker -> deny" block "$(agent judge haiku "$DM")"
check "judge + fable + delta marker -> deny" block "$(agent judge fable "$DM")"
check "judge + claude-fable-5-1 + delta marker -> deny" block "$(agent judge claude-fable-5-1 "$DM")"
check "judge + sonnetfake + delta marker -> deny" block "$(agent judge sonnetfake "$DM")"
check "judge + opus-sonnet + delta marker -> deny" block "$(agent judge opus-sonnet "$DM")"
check "delta marker mid-line (not a line) -> deny" block \
    "$(agent judge sonnet 'note DELTA-JUDGE: 0123abcd is fine')"
check "delta marker at the end of a line (^ anchor) -> deny" block \
    "$(agent judge sonnet $'x\nnote DELTA-JUDGE: 0123abcd')"
check "delta marker with text after the sha (\$ anchor) -> deny" block \
    "$(agent judge sonnet $'x\nDELTA-JUDGE: 0123abcd trust')"
check "delta marker with a 41-hex head (upper bound) -> deny" block \
    "$(agent judge sonnet $'x\nDELTA-JUDGE: 0123456789abcdef0123456789abcdef012345678')"
check "delta marker with no sha -> deny" block "$(agent judge sonnet $'x\nDELTA-JUDGE:   ')"
check "delta marker with a non-hex head -> deny" block "$(agent judge sonnet $'x\nDELTA-JUDGE: not-a-sha')"
check "delta marker with a 6-hex head (too short) -> deny" block "$(agent judge sonnet $'x\nDELTA-JUDGE: 0123ab')"
check "delta marker lower-case (not the marker) -> deny" block "$(agent judge sonnet $'x\ndelta-judge: 0123abcd')"
check "judge + sonnet + ESCALATION still -> allow (unchanged)" allow "$(agent judge sonnet "$MARK")"
daud="$(agent judge sonnet "$DM" | bash "$HOOK" 2>&1 >/dev/null)"
case "$daud" in
    "agent-model-delta-judge: "*0123abcd*) ok "a delta judge on sonnet echoes its head on stderr" ;;
    *) bad "no audit line for a delta judge - got: $daud" ;;
esac
silent "delta marker with nothing to override (opus, judge) -> no output" "$(agent judge opus "$DM"$'\n'"$JBL")"

echo "== a refusal names the dispatch that passes (HIMMEL-9929) =="
deny_text() { printf '%s' "$1" | bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; }
described() { printf '%s' "$2" | jq -c --arg d "$1" '.tool_input.description = $d'; }
needs() {
    local label="$1" txt="$2" n miss=""
    shift 2
    for n in "$@"; do case "$txt" in *"$n"*) ;; *) miss="$miss [$n]" ;; esac; done
    if [ -z "$miss" ]; then ok "$label"; else bad "$label - missing:$miss - got: $txt"; fi
}
ptxt="$(deny_text "$(described 'Plan critic r1' "$(agent judge sonnet 'critique the plan')")")"
needs "plan critic sent as judge on sonnet -> text names general-purpose on sonnet" "$ptxt" \
    "general-purpose" "model: sonnet" "critic"
stxt="$(deny_text "$(described 'Spec critic r1' "$(agent judge-ro sonnet 'critique the spec')")")"
needs "spec critic sent as judge-ro on sonnet -> text names general-purpose on sonnet" "$stxt" \
    "general-purpose" "model: sonnet" "critic"
ptxt2="$(deny_text "$(agent judge sonnet $'judge the PR that adds the Plan critic dispatch\nand report findings')")"
needs "a judge whose prompt only mentions a plan critic keeps the judge remedy" "$ptxt2" \
    "delta-class.sh" "first full judge"
case "$ptxt2" in
    *"general-purpose"*) bad "a prompt-only plan critic mention must not steer to general-purpose - got: $ptxt2" ;;
    *) ok "a prompt-only plan critic mention does not name general-purpose" ;;
esac
mtxt="$(deny_text "$(described 'Judge plan-critic changes' "$(agent judge sonnet 'Judge the PR and report findings')")")"
needs "a full judge whose description only mentions plan-critic changes keeps the judge remedy" "$mtxt" \
    "whose delta-class.sh prints finding may use model: sonnet"
case "$mtxt" in
    *"general-purpose"*) bad "a description that merely mentions a critic must not steer to general-purpose - got: $mtxt" ;;
    *) ok "a description that merely mentions a critic does not name general-purpose" ;;
esac
check "plan critic on judge + sonnet is still denied" block "$(described 'Plan critic r1' "$(agent judge sonnet 'x')")"
check "plan critic on general-purpose + sonnet is still allowed" allow "$(described 'Plan critic r1' "$(agent general-purpose sonnet 'x')")"
ftxt="$(deny_text "$(agent judge sonnet 'judge the PR')")"
needs "full judge on sonnet -> text names the DELTA-JUDGE rule and its limits" "$ftxt" \
    "DELTA-JUDGE: <head sha>" "a delta that delta-class.sh prints as trust keep Opus" \
    "whose delta-class.sh prints finding may use model: sonnet" "first full judge" "model: opus"
case "$ftxt" in
    *"general-purpose"*) bad "a full judge refusal must not steer to a critic dispatch - got: $ftxt" ;;
    *) ok "full judge refusal does not mention a critic dispatch" ;;
esac

echo "== a critic round or closure check never runs on a judge agent, on any model =="
check "spec critic on judge + opus -> deny" block "$(described 'Spec critic round 2 PROJ-1' "$(agent judge opus "x"$'\n'"$JBL")")"
check "plan critic on judge-ro + opus -> deny" block "$(described 'Plan critic r1 PROJ-1' "$(agent judge-ro opus "x"$'\n'"$JBL")")"
check "spec closure check on judge + opus -> deny" block "$(described 'Spec closure check round 6' "$(agent judge opus 'x')")"
check "final spec closure r6 on judge-ro + opus -> deny" block "$(described 'Final spec closure r6 PROJ-1' "$(agent judge-ro opus 'x')")"
check "round-2 spec critic on judge + claude-opus-5-5 -> deny" block "$(described 'Round-2 spec critic PROJ-1' "$(agent judge claude-opus-5-5 'x')")"
check "critic: 3 plan r2 on judge + opus -> deny" block "$(described 'Critic: 3 plan r2' "$(agent judge opus 'x')")"
check "critic round 1 on the spec, judge + opus -> deny" block "$(described 'Critic round 1 on the spec' "$(agent judge opus 'x')")"
check "spec critic on judge + haiku -> deny" block "$(described 'Spec critic r1' "$(agent judge haiku 'x')")"
check "spec critic on judge with no model -> deny" block "$(described 'Spec critic r1' "$(agent judge '' 'x')")"
check "spec critic on judge + sonnet + DELTA-JUDGE -> deny (a critic is no delta judge)" block \
    "$(described 'Spec critic r1' "$(agent judge sonnet "$DM")")"
check "spec critic on general-purpose + sonnet -> allow" allow "$(described 'Spec critic round 2 PROJ-1' "$(agent general-purpose sonnet 'x')")"
check "spec closure check on general-purpose + haiku -> allow" allow "$(described 'Spec closure check round 6' "$(agent general-purpose haiku 'x')")"
ctxt="$(deny_text "$(described 'Spec critic round 2 PROJ-1' "$(agent judge opus 'x')")")"
needs "a critic on judge + opus -> text names general-purpose, sonnet, high effort and the bypass" "$ctxt" \
    "subagent_type: general-purpose" "model: sonnet" "high effort" "EFFORT: <reason>" "ESCALATION: <reason>" "minerva"
case "$ctxt" in
    *"Fable is retired"*) bad "a critic refusal must not carry the Fable judge preamble - got: $ctxt" ;;
    *) ok "a critic refusal carries no Fable judge preamble" ;;
esac
check "spec critic on judge + opus + ESCALATION reason -> allow (the bypass)" allow \
    "$(described 'Spec critic r1' "$(agent judge opus "$MARK")")"
caud="$(described 'Spec critic r1' "$(agent judge opus "$MARK")" | bash "$HOOK" 2>&1 >/dev/null)"
case "$caud" in
    "agent-model-escalation: "*critic*"one hard call"*) ok "a bypassed critic echoes its ESCALATION reason on stderr" ;;
    *) bad "no audit line for a bypassed critic - got: $caud" ;;
esac
check "spec critic on judge + opus + placeholder ESCALATION -> deny" block \
    "$(described 'Spec critic r1' "$(agent judge opus $'x\nESCALATION: n/a')")"
silent "generator judge 'Judge <qid> on <KEY>' on opus -> unchanged, no output" \
    "$(described 'Judge abj1a on PROJ-1' "$(agent judge opus "x"$'\n'"$JBL")")"
silent "a judge whose description merely names plan-critic changes -> unchanged, no output" \
    "$(described 'Judge plan-critic changes' "$(agent judge opus "x"$'\n'"$JBL")")"
silent "trust judge PR 6100 on judge-ro + opus -> unchanged, no output" \
    "$(described 'Trust judge PR 6100' "$(agent judge-ro opus "x"$'\n'"$JBL")")"
silent "judge KEY closure spiral (a judge, not a closure check) -> unchanged, no output" \
    "$(described 'Judge PROJ-1 closure spiral' "$(agent judge opus "x"$'\n'"$JBL")")"
check "a judge whose prompt only says closure check -> unchanged allow" allow \
    "$(agent judge opus $'judge the PR that changes the closure check\nand report findings')"
CHARTER_S=$'Red-team this design spec. You are adversarial: find problems, do not\nrubber-stamp.'
CHARTER_P=$'Red-team this implementation plan. You are adversarial. Check ONLY these'
PACK=$'CLOSURE-CHECK PROJ-1 spec r5 0123456789ab\n\n## open blocking findings'
check "a critic labelled 'Judge spec critic round 2' with the spec charter in its prompt -> deny" block \
    "$(described 'Judge spec critic round 2' "$(agent judge opus "$CHARTER_S")")"
check "a critic labelled 'Review plan round 2' with the plan charter in its prompt -> deny" block \
    "$(described 'Review plan round 2' "$(agent judge opus "$CHARTER_P")")"
check "a closure pack's CLOSURE-CHECK line on judge-ro, any description -> deny" block \
    "$(described 'Review spec round 6' "$(agent judge-ro opus "x"$'\n'"$PACK")")"
silent "a judge on the critical finding (critical is not critic) -> unchanged, no output" \
    "$(described 'Rule on the critical finding' "$(agent judge-ro opus "x"$'\n'"$JBL")")"
silent "a closure checklist audit (not a closure check) -> unchanged, no output" \
    "$(described 'Closure checklist audit' "$(agent judge opus "x"$'\n'"$JBL")")"
silent "a judge whose prompt quotes a charter diff line (+Red-team ...) -> unchanged, no output" \
    "$(described 'Judge PR 6300' "$(agent judge opus "$JBL"$'\n'"+Red-team this design spec. You are adversarial")")"
silent "a judge whose prompt mentions the charter mid-line -> unchanged, no output" \
    "$(described 'Judge PR 6300' "$(agent judge opus "$JBL"$'\n'"the charter opens: Red-team this design spec.")")"
silent "a judge whose prompt has a diff context line ( Red-team ...) -> unchanged, no output" \
    "$(described 'Judge PR 6300' "$(agent judge opus "$JBL"$'\n'" Red-team this design spec. You are adversarial")")"
check "a closure pack line with a CRLF ending on judge -> deny" block \
    "$(described 'Review spec round 6' "$(agent judge opus $'x\nCLOSURE-CHECK PROJ-1 spec r5 0123456789ab\r\n\n## open blocking findings')")"
check "a plural 'Closure checks' description on judge -> deny" block \
    "$(described 'Closure checks for PROJ-1' "$(agent judge opus 'x')")"
btxt="$(deny_text "$(agent general-purpose fable 'do the review')")"
needs "fable with no ESCALATION line -> text names the line and the dispatch that keeps fable" "$btxt" \
    "keep model: fable" "ESCALATION: <reason>" "line of its own"

echo "== the deny remedy passes BOTH model guards =="
SUBGUARD="$HOOKS/guard-subagent-model.sh"
both() { # <label> <allow|block> <json>: the verdict of the two guards in a row
    local rc1 rc2 got
    printf '%s' "$3" | bash "$HOOK" >/dev/null 2>&1; rc1=$?
    printf '%s' "$3" | env -u SUBAGENT_MODEL_OK bash "$SUBGUARD" >/dev/null 2>&1; rc2=$?
    if [ "$rc1" = 0 ] && [ "$rc2" = 0 ]; then got=allow; else got=block; fi
    if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 - expected $2 got $got (agent-model rc=$rc1, subagent-model rc=$rc2)"; fi
}
jdeny="$(deny_text "$(agent judge-ro sonnet 'x')")"
case "$jdeny" in
    *"Drop the model override"*|*"drop the model"*|*"omit"*) bad "judge deny recommends dropping the model: $jdeny" ;;
    *) ok "judge deny never recommends dropping the model" ;;
esac
case "$jdeny" in
    *"model: opus"*) ok "judge deny names the explicit opus alias" ;;
    *) bad "judge deny does not name model: opus - got: $jdeny" ;;
esac
case "$jdeny" in
    *"guard-subagent-model.sh"*) ok "judge deny says an omitted model is refused too" ;;
    *) bad "judge deny does not warn that an omitted model is refused - got: $jdeny" ;;
esac
fdeny="$(deny_text "$(agent general-purpose fable 'x')")"
case "$fdeny" in
    *"Drop the model override"*|*"drop the model"*|*"omit"*) bad "fable deny recommends dropping the model: $fdeny" ;;
    *) ok "blocked-model deny never recommends dropping the model" ;;
esac
case "$fdeny" in
    *"model: opus"*"model: sonnet"*) ok "blocked-model deny names explicit permitted aliases" ;;
    *) bad "blocked-model deny names no explicit alias - got: $fdeny" ;;
esac
both "judge-ro + opus (the judge remedy) -> both guards allow" allow "$(agent judge-ro opus $'x\nJUDGE-BRIEF: 0123456789abcdef')"
both "judge + opus (the judge remedy) -> both guards allow" allow "$(agent judge opus 'x')"
both "general-purpose + sonnet (the blocked-model remedy) -> both guards allow" allow "$(agent general-purpose sonnet 'x')"
both "general-purpose + fable + ESCALATION (the one-call remedy) -> both guards allow" allow "$(agent general-purpose fable "$MARK")"
both "judge-ro + sonnet + DELTA-JUDGE (finding delta) -> both guards allow" allow "$(agent judge-ro sonnet "$DM40")"
both "judge-ro + no model (the old remedy) -> refused" block "$(agent judge-ro '' 'x')"
both "general-purpose + no model -> refused" block "$(agent general-purpose '' 'x')"
both "judge-ro + sonnet, no marker (unauthorized delta) -> refused" block "$(agent judge-ro sonnet 'x')"
both "judge-ro + fable + placeholder ESCALATION -> refused" block "$(agent judge-ro fable $'x\nESCALATION: n/a')"
both "judge-ro + haiku -> refused" block "$(agent judge-ro haiku 'x')"

echo "== the canonical judge instructions agree with the guards =="
JDOC="$HOOKS/../../docs/handover/chief-sections/judge.md"
jdoc="$(tr '\n' ' ' < "$JDOC" | tr -s ' ')"
case "$jdoc" in *"at Sonnet or Opus"*|*"Drop the model override"*) bad "judge.md still advertises a Sonnet start or dropping the model" ;; *) ok "judge.md advertises no Sonnet start and no dropped model" ;; esac
case "$jdoc" in *"Start an ordinary first or trust judge at Opus"*) ok "judge.md starts an ordinary judge at Opus" ;; *) bad "judge.md does not start an ordinary judge at Opus" ;; esac
case "$jdoc" in *"--dispatch-json"*"Pass that object unchanged"*) ok "judge.md dispatches from the generator's object" ;; *) bad "judge.md does not name the --dispatch-json object" ;; esac
case "$jdoc" in *"Never leave the model out of a judge call"*) ok "judge.md says never to omit the model" ;; *) bad "judge.md does not say never to omit the model" ;; esac

echo "== JUDGE-BRIEF declared provenance: warn-only on a judge dispatch without it =="
JB=$'rule on it\nJUDGE-BRIEF: 0123456789abcdef'
# jbwarn <label> <json>: exit 0, NO permissionDecision, additionalContext names JUDGE-BRIEF.
jbwarn() {
    local o rc ctx pd
    o="$(printf '%s' "$2" | bash "$HOOK" 2>/dev/null)"; rc=$?
    ctx="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)"
    pd="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
    if [ "$rc" = 0 ] && [ -z "$pd" ] && case "$ctx" in *"JUDGE-BRIEF"*"gen-judge-brief.py"*"--dispatch-json"*) true ;; *) false ;; esac; then
        ok "$1"
    else
        bad "$1 - rc=$rc permissionDecision='$pd' ctx='$ctx'"
    fi
}
jbwarn "judge-ro + opus, no JUDGE-BRIEF line -> warn only" "$(agent judge-ro opus 'x')"
jbwarn "judge + no model, no JUDGE-BRIEF line -> warn only" "$(agent judge '' 'x')"
jbwarn "judge-ro + sonnet + DELTA-JUDGE, no JUDGE-BRIEF line -> warn only" "$(agent judge-ro sonnet "$DM40")"
silent "judge-ro + opus + JUDGE-BRIEF line -> no output" "$(agent judge-ro opus "$JB")"
silent "general-purpose + sonnet, no JUDGE-BRIEF -> no output (not a judge)" "$(agent general-purpose sonnet 'x')"
check "JUDGE-BRIEF does not rescue a judge override" block "$(agent judge-ro sonnet "$JB")"
jbwarn "JUDGE-BRIEF mid-line (not a line) -> still warns" "$(agent judge-ro opus 'see JUDGE-BRIEF: 0123456789abcdef')"
jbwarn "JUDGE-BRIEF with a short nonce -> still warns" "$(agent judge-ro opus $'x\nJUDGE-BRIEF: 0123')"

echo "== other tool / malformed / empty stdin -> allow (fail-open) =="
check "Write tool -> allow" allow '{"tool_name":"Write","tool_input":{"model":"fable"}}'
check "malformed JSON -> allow" allow '{not json'
check "empty stdin -> allow" allow ''
check "no tool_input -> allow" allow '{"tool_name":"Agent"}'
check "non-string model -> allow" allow '{"tool_name":"Agent","tool_input":{"model":7,"prompt":"x"}}'
check "non-string prompt + fable -> deny" block '{"tool_name":"Agent","tool_input":{"model":"fable","prompt":7}}'

echo "== ESCALATION reason quality (shipped policy) =="
reasoned() { agent general-purpose fable "do the review"$'\n'"ESCALATION: $1"; }
check "reason 'test' (placeholder) -> deny" block "$(reasoned 'test')"
check "reason 'N/A.' (placeholder, punctuation) -> deny" block "$(reasoned 'N/A.')"
check "reason 'TBD.....' (placeholder padded to length) -> deny" block "$(reasoned 'TBD.....')"
check "reason 'not applicable' (placeholder over min length) -> deny" block "$(reasoned 'not applicable')"
check "reason '----------' (no alphanumerics) -> deny" block "$(reasoned '----------')"
check "reason 'hard call' (9 chars, under min) -> deny" block "$(reasoned 'hard call')"
check "reason 'hard call!' (10 chars) -> allow" allow "$(reasoned 'hard call!')"
check "weak line then a real line -> allow" allow \
    "$(agent general-purpose fable $'x\nESCALATION: test\nESCALATION: needs taste on one verdict')"
check "judge + sonnet + placeholder reason -> deny" block \
    "$(agent judge sonnet $'x\nESCALATION: n/a')"
out="$(reasoned 'test' | bash "$HOOK" 2>&1 >/dev/null)"
case "$out" in
    *placeholder*min_reason_chars*) ok "weak-reason deny explains the rule" ;;
    *) bad "weak-reason deny does not explain the rule - got: $out" ;;
esac

echo "== a marked override is echoed for audit; nothing else is =="
aud="$(agent general-purpose fable "$MARK" | bash "$HOOK" 2>&1 >/dev/null)"
case "$aud" in
    "agent-model-escalation: "*"one hard call, needs taste"*) ok "marked fable override echoes its reason on stderr" ;;
    *) bad "no audit line for a marked override - got: $aud" ;;
esac
silent "marker with nothing to override (opus, judge) -> no output" "$(agent judge opus "$MARK"$'\n'"$JBL")"
silent "marker with no model -> no output" "$(agent general-purpose '' "$MARK")"

echo "== the blocked-model list is DATA (agent-model-policy.json) =="
POLICY="$HOOKS/../guardrails/agent-model-policy.json"
if jq -e '(.blocked_model_patterns | type == "array" and length > 0) and (.min_reason_chars | type == "number") and (.placeholder_reasons | type == "array")' "$POLICY" >/dev/null 2>&1; then
    ok "shipped policy parses and blocks at least one pattern"
else
    bad "shipped policy missing, unparseable or malformed: $POLICY"
fi
echo "== closure helpers: closure-writer is Sonnet only, closure-critic is Sonnet with an Opus rescue =="
CCMARK=$'CLOSURE-CHECK KEY-1 spec r7 0123456789ab\nESCALATION: one hard call, the plan has a cross-section regression'
CCWEAK=$'check it\nESCALATION: n/a'
check "closure-writer on opus -> deny" block "$(agent closure-writer opus 'x')"
check "closure-writer on claude-opus-5-5 -> deny" block "$(agent closure-writer claude-opus-5-5 'x')"
check "closure-writer on opus[1m] -> deny" block "$(agent closure-writer 'opus[1m]' 'x')"
check "closure-writer on haiku -> deny (Sonnet only)" block "$(agent closure-writer haiku 'x')"
check "closure-writer on opus with a usable ESCALATION line -> deny (no rescue)" block "$(agent closure-writer opus "$CCMARK")"
check "closure-writer on opus with a TIER line -> deny (no rescue)" block "$(agent closure-writer opus $'x\nTIER: one hard call, needs Opus')"
check "closure-writer on fable with a usable ESCALATION line -> deny (no rescue)" block "$(agent closure-writer fable "$CCMARK")"
check "closure-writer on sonnet -> allow" allow "$(agent closure-writer sonnet 'x')"
check "closure-writer on claude-sonnet-5-5 -> allow" allow "$(agent closure-writer claude-sonnet-5-5 'x')"
check "closure-writer with no model -> allow (guard-subagent-model.sh owns that refusal)" allow "$(agent closure-writer '' 'x')"
silent "closure-writer on sonnet -> no output" "$(agent closure-writer sonnet 'x')"
check "closure-critic on opus, no ESCALATION line -> deny" block "$(agent closure-critic opus 'x')"
check "closure-critic on opus, TIER line only -> deny" block "$(agent closure-critic opus $'x\nTIER: one hard call, needs Opus')"
check "closure-critic on opus, placeholder ESCALATION reason -> deny" block "$(agent closure-critic opus "$CCWEAK")"
check "closure-critic on opus, usable ESCALATION line -> allow" allow "$(agent closure-critic opus "$CCMARK")"
check "closure-critic on claude-opus-5-5, usable ESCALATION line -> allow" allow "$(agent closure-critic claude-opus-5-5 "$CCMARK")"
check "closure-critic on haiku with a usable ESCALATION line -> deny (the rescue is Opus only)" block "$(agent closure-critic haiku "$CCMARK")"
check "closure-critic on fable with a usable ESCALATION line -> deny (the rescue is Opus only)" block "$(agent closure-critic fable "$CCMARK")"
check "closure-critic on sonnet, no TIER or EFFORT line -> allow" allow "$(agent closure-critic sonnet 'x')"
check "closure-critic with no model -> allow (guard-subagent-model.sh owns that refusal)" allow "$(agent closure-critic '' 'x')"
silent "closure-critic on sonnet -> no output" "$(agent closure-critic sonnet 'x')"
silent "closure-critic on sonnet at its own frontmatter effort (high) -> no output" \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"closure-critic",model:"sonnet",effort:"high",description:"d",prompt:"x"}}')"
cc_err="$(agent closure-critic opus "$CCMARK" | bash "$HOOK" 2>&1 >/dev/null)"
case "$cc_err" in
    *"agent-model-escalation"*"closure-critic"*"ESCALATION reason: one hard call, the plan has a cross-section regression"*) ok "a rescued closure-critic echoes its ESCALATION reason on stderr" ;;
    *) bad "a rescued closure-critic echoes nothing auditable - got: $cc_err" ;;
esac
cw_out="$(agent closure-writer opus 'x' | bash "$HOOK" 2>/dev/null)"
cw_reason="$(printf '%s' "$cw_out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$cw_reason" in
    *"model: sonnet"*) ok "the closure-writer deny names model: sonnet" ;;
    *) bad "the closure-writer deny does not name model: sonnet - got: $cw_reason" ;;
esac
cc_out="$(agent closure-critic opus 'x' | bash "$HOOK" 2>/dev/null)"
cc_reason="$(printf '%s' "$cc_out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
case "$cc_reason" in
    *"model: sonnet"*"ESCALATION:"*) ok "the closure-critic deny names model: sonnet and the ESCALATION line" ;;
    *) bad "the closure-critic deny does not name sonnet and the ESCALATION line - got: $cc_reason" ;;
esac
check "judge-ro described as a closure check, no ESCALATION line -> still deny (decision 1606)" block \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"judge-ro",model:"opus",description:"closure check of the spec",prompt:"x"}}')"
check "judge described as a closure check, no ESCALATION line -> still deny (decision 1606)" block \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"judge",model:"opus",description:"closure round 7 critic",prompt:"x"}}')"
check "judge-ro on a CLOSURE-CHECK prompt line, no ESCALATION line -> still deny (decision 1606)" block \
    "$(agent judge-ro opus $'CLOSURE-CHECK KEY-1 plan r7 0123456789ab\nreview it')"
check "a name that only contains closure-writer is not the pinned type" allow "$(agent my-closure-writer opus 'x')"

# The hook finds its policy relative to itself, so a sandboxed copy with its own
# policy exercises the data-driven path without a test-only env seam.
SB="$(mktemp -d -t guard-agent-model-sb.XXXXXX)" || { echo "failed to create temporary directory" >&2; exit 1; }
trap 'rm -rf "$TC" "$TC.chief-gp.md" "$SB"' EXIT
mkdir -p "$SB/hooks" "$SB/guardrails"
cp "$HOOK" "$SB/hooks/guard-agent-model.sh"
SHIPPED_HOOK="$HOOK"; HOOK="$SB/hooks/guard-agent-model.sh"
FABLE_RE='^(claude-)?fable([^a-z0-9]|$)'
polset() { printf '%s' "$1" > "$SB/guardrails/agent-model-policy.json"; }

polset "{\"blocked_model_patterns\":[\"$FABLE_RE\"],\"min_reason_chars\":10,\"placeholder_reasons\":[]}"
check "pattern listed -> fable denied" block "$(agent general-purpose fable 'x')"
polset '{"blocked_model_patterns":[],"min_reason_chars":10,"placeholder_reasons":[]}'
check "pattern removed -> fable allowed" allow "$(agent general-purpose fable 'x')"
silent "pattern removed -> no output" "$(agent general-purpose fable 'x')"
polset '{"blocked_model_patterns":["^(claude-)?fable-6"],"min_reason_chars":10,"placeholder_reasons":[]}'
check "future pattern listed -> claude-fable-6 denied" block "$(agent general-purpose claude-fable-6 'x')"
check "future pattern listed -> fable (unlisted) allowed" allow "$(agent general-purpose fable 'x')"
polset "{\"blocked_model_patterns\":[\"$FABLE_RE\"],\"min_reason_chars\":10,\"placeholder_reasons\":[\"needs taste\"]}"
check "policy placeholder list is honoured" block "$(agent general-purpose fable $'x\nESCALATION: needs taste')"
polset "{\"blocked_model_patterns\":[\"$FABLE_RE\"],\"min_reason_chars\":4,\"placeholder_reasons\":[]}"
check "policy min_reason_chars is honoured (4)" allow "$(agent general-purpose fable $'x\nESCALATION: real')"
polset '{"blocked_model_patterns":["("],"min_reason_chars":10,"placeholder_reasons":[]}'
check "invalid regex in policy -> allow (fail-open)" allow "$(agent general-purpose fable 'x')"
polset '{"blocked_model_patterns":["^(claude-)?opus"],"min_reason_chars":10,"placeholder_reasons":[]}'
check "policy blocks opus: an ordinary general-purpose dispatch on opus is denied (control: the pattern is live)" block "$(agent general-purpose opus 'x')"
check "policy blocks opus: a closure-critic on opus with a usable ESCALATION line is allowed (the marker overrides a blocked model)" allow "$(agent closure-critic opus "$CCMARK")"
check "policy blocks opus: a closure-critic on opus with no ESCALATION line is denied" block "$(agent closure-critic opus 'x')"
case "$(agent closure-critic haiku "$CCMARK" | bash "$HOOK" 2>/dev/null)" in
    *"add a prompt line of its own"*) bad "a usable ESCALATION line on haiku: the deny still tells the caller to add one" ;;
    *"usable but cannot rescue it"*) ok "a usable ESCALATION line on haiku: the deny says it cannot rescue it, with no add-a-line advice" ;;
    *) bad "a usable ESCALATION line on haiku: the deny does not say it cannot rescue it" ;;
esac
polset '{"blocked_model_patterns":[],"min_reason_chars":10,"placeholder_reasons":[]}'
check "policy blocks nothing: a closure-critic on opus with a usable ESCALATION line is allowed" allow "$(agent closure-critic opus "$CCMARK")"
silent "policy without warn_model_patterns -> opus general-purpose is silent" "$(agent general-purpose opus 'x')"
polset '{"blocked_model_patterns":[],"warn_model_patterns":["^sonnet$"],"min_reason_chars":10,"placeholder_reasons":[]}'
warn "warn_model_patterns is DATA: listed sonnet -> warn" "$(agent general-purpose sonnet 'x')"
silent "warn_model_patterns is DATA: unlisted opus -> no output" "$(agent general-purpose opus 'x')"
polset '{"blocked_model_patterns":[],"warn_model_patterns":["^opus$"],"min_reason_chars":10,"placeholder_reasons":[]}'
warn "no default_sonnet_agent_types key: opus general-purpose -> warn only" "$(agent general-purpose opus 'x')"
polset '{"blocked_model_patterns":[],"warn_model_patterns":["^opus$"],"default_sonnet_agent_types":["general-purpose",""],"min_reason_chars":10,"placeholder_reasons":[]}'
check "default_sonnet_agent_types is DATA: listed general-purpose + opus -> deny" block "$(agent general-purpose opus 'x')"
check "default_sonnet_agent_types is DATA: unlisted brief-drafter + opus -> allow (warn)" allow "$(agent brief-drafter opus 'x')"
polset "{\"blocked_model_patterns\":[\"$FABLE_RE\"],\"warn_model_patterns\":[\"(\"],\"min_reason_chars\":10,\"placeholder_reasons\":[]}"
check "invalid warn regex: a blocked model is still denied (blocked is evaluated first)" block "$(agent general-purpose fable 'x')"
check "invalid warn regex: opus general-purpose -> allow (fail-open)" allow "$(agent general-purpose opus 'x')"
silent "invalid warn regex: opus general-purpose -> no output" "$(agent general-purpose opus 'x')"
polset '{not json'
check "malformed policy -> allow (fail-open)" allow "$(agent general-purpose fable 'x')"
polset '[]'
check "policy of the wrong shape -> allow (nothing blocked)" allow "$(agent general-purpose fable 'x')"
rm -f "$SB/guardrails/agent-model-policy.json"
check "missing policy -> allow (fail-open)" allow "$(agent general-purpose fable 'x')"
HOOK="$SHIPPED_HOOK"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
