#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-agent-model.sh.

set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-agent-model.sh"
JUDGE="$HOOKS/../../.claude/agents/judge-ro.md"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

agent() {
    jq -cn --arg t "$1" --arg m "$2" --arg p "$3" \
        '{tool_name:"Agent",tool_input:({description:"d",prompt:$p}
          + (if $t != "" then {subagent_type:$t} else {} end)
          + (if $m != "" then {model:$m} else {} end))}'
}

check() {
    local label="$1" expect="$2" json="$3" rc got
    printf '%s' "$json" | bash "$HOOK" >/dev/null 2>&1
    rc=$?
    case "$rc" in 0) got=allow ;; 2) got=block ;; *) got="?(rc=$rc)" ;; esac
    if [ "$got" = "$expect" ]; then ok "$label"; else bad "$label - expected $expect got $got"; fi
}

silent() {
    local out rc
    out="$(printf '%s' "$2" | bash "$HOOK" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1 - expected exit 0 and no output, got rc=$rc: $out"; fi
}

MARK=$'do the review\nREASON: one hard call, needs taste'
LEGACY_ESC=$'do the review\nESCALATION: one hard call, needs taste'
JBL='JUDGE-BRIEF: 0123456789abcdef'
JBX="x"$'\n'"$JBL"

echo "== Fable is no longer blocked here (guard-subagent-model.sh gates an off-route call) =="
check "general-purpose + fable, no reason -> allow" allow "$(agent general-purpose fable 'do the review')"
silent "general-purpose + fable -> no output" "$(agent general-purpose fable 'do the review')"

echo "== other tiers / no model -> allow, zero output (the route check owns the model and effort of a helper) =="
check "model opus on a named Sonnet helper, no TIER line -> allow (guard-subagent-model.sh decides)" allow "$(agent ticket-auditor opus 'x')"
check "model opus on Explore, no TIER line -> allow" allow "$(agent Explore opus 'x')"
check "model sonnet -> allow" allow "$(agent general-purpose sonnet 'x')"
check "model haiku -> allow" allow "$(agent general-purpose haiku 'x')"
check "no model -> allow" allow "$(agent general-purpose '' 'x')"
silent "model sonnet -> no output" "$(agent general-purpose sonnet 'x')"
silent "no model -> no output" "$(agent general-purpose '' 'x')"

echo "== an Opus helper with no TIER or EFFORT line passes this hook silently =="
TIERMARK=$'do the audit\nTIER: one verdict-grade call, needs Opus'
for h in general-purpose claude brief-drafter ticket-auditor page-reviewer comment-sicko edit-runner haiku-worker Explore; do
    silent "$h + opus, no TIER line -> allowed silently" "$(agent $h opus 'x')"
    silent "$h + opus + placeholder TIER reason -> allowed silently" "$(agent $h opus $'x\nTIER: n/a')"
done
silent "untyped dispatch + opus -> allowed silently" "$(agent '' opus 'x')"
silent "general-purpose + opus[1m] -> allowed silently" "$(agent general-purpose 'opus[1m]' 'x')"
silent "general-purpose + opus + TIER reason -> allowed silently" "$(agent general-purpose opus "$TIERMARK")"
silent "judge + opus + JUDGE-BRIEF -> no output (its own tier)" "$(agent judge opus "$JBX")"
silent "judge-ro + opus + JUDGE-BRIEF -> no output (its own tier)" "$(agent judge-ro opus "$JBX")"
silent "general-purpose + opus-sonnet (opus-prefixed, not Opus) -> no output" "$(agent general-purpose opus-sonnet 'x')"
silent "general-purpose + opusfake -> no output" "$(agent general-purpose opusfake 'x')"
check "general-purpose + fable, no reason -> allowed here" allow "$(agent general-purpose fable 'x')"

echo "== effort never warns or denies here (the route check owns it) =="
agent_e() { agent "$1" "$2" "$4" | jq -c --arg e "$3" '.tool_input.effort = $e'; }
for e in high xhigh max HIGH medium low highest; do
    silent "sonnet + effort $e, no EFFORT line -> allowed silently" "$(agent_e general-purpose sonnet "$e" 'x')"
done
silent "no model + effort high -> allowed silently" "$(agent_e general-purpose '' high 'x')"
silent "comment-sicko + effort high -> allowed silently" "$(agent_e comment-sicko '' high 'x')"
silent "opus brief-drafter + effort high, no lines -> allowed silently" "$(agent_e brief-drafter opus high 'x')"
silent "opus general-purpose + effort xhigh + TIER, no EFFORT line -> allowed silently" "$(agent_e general-purpose opus xhigh "$TIERMARK")"
silent "opus Explore + no effort at all -> allowed silently" "$(agent Explore opus 'x')"
silent "judge + effort high (this hook reads no effort) -> no output" "$(agent_e judge '' high "$JBX")"
silent "judge-ro + opus + effort high (this hook reads no effort) -> no output" "$(agent_e judge-ro opus high "$JBX")"
silent "non-string effort -> no output" '{"tool_name":"Agent","tool_input":{"model":"sonnet","effort":7,"prompt":"x"}}'
silent "effort high on a non-Agent tool -> no output" '{"tool_name":"Write","tool_input":{"effort":"high"}}'
check "fable + effort high, no reason -> allowed here" allow "$(agent_e general-purpose fable high 'x')"
check "judge + sonnet + effort high, no marker -> still denied" block "$(agent_e judge sonnet high 'x')"
check "fable + effort high + REASON -> allow (the reason is stated)" allow "$(agent_e general-purpose fable high "$MARK")"

echo "== the helper tier table agrees with the agent frontmatter (model + effort) =="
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

echo "== a declared delta judge may run on Sonnet (the ROUTE line replaces DELTA-JUDGE) =="
DM=$'ROUTE: judge re-judge finding 0123abcd\nre-judge the later push'
DM40=$'ROUTE: judge re-judge finding 2f3d9f2eaac380825975e21b932e576bf9d32c7b\nre-judge the later push'
check "judge + sonnet + ROUTE re-judge finding -> allow" allow "$(agent judge sonnet "$DM")"
check "judge-ro + sonnet + ROUTE re-judge finding -> allow" allow "$(agent judge-ro sonnet "$DM")"
check "judge + claude-sonnet-5-5 + 40-hex ROUTE line -> allow" allow "$(agent judge claude-sonnet-5-5 "$DM40")"
check "judge + sonnet[1m] (suffixed alias) + ROUTE line -> allow" allow "$(agent judge 'sonnet[1m]' "$DM")"
check "plugin-namespaced judge + sonnet + ROUTE line -> allow" allow "$(agent himmel-ops:judge sonnet "$DM")"
check "judge + sonnet, no ROUTE line -> deny" block "$(agent judge sonnet 're-judge the later push')"
check "judge + haiku + ROUTE line -> deny" block "$(agent judge haiku "$DM")"
check "judge + fable + ROUTE line -> deny" block "$(agent judge fable "$DM")"
check "judge + claude-fable-5-1 + ROUTE line -> deny" block "$(agent judge claude-fable-5-1 "$DM")"
check "judge + sonnetfake + ROUTE line -> deny" block "$(agent judge sonnetfake "$DM")"
check "judge + opus-sonnet + ROUTE line -> deny" block "$(agent judge opus-sonnet "$DM")"
check "ROUTE line not on the first line -> deny" block \
    "$(agent judge sonnet $'x\nROUTE: judge re-judge finding 0123abcd')"
check "ROUTE line mid-line (not a line) -> deny" block \
    "$(agent judge sonnet 'note ROUTE: judge re-judge finding 0123abcd is fine')"
check "ROUTE line with text after the sha -> deny" block \
    "$(agent judge sonnet $'ROUTE: judge re-judge finding 0123abcd trust\nx')"
check "ROUTE line with a 41-hex head (upper bound) -> deny" block \
    "$(agent judge sonnet $'ROUTE: judge re-judge finding 0123456789abcdef0123456789abcdef012345678\nx')"
check "ROUTE line with no sha -> deny" block "$(agent judge sonnet $'ROUTE: judge re-judge finding   \nx')"
check "ROUTE line with a non-hex head -> deny" block "$(agent judge sonnet $'ROUTE: judge re-judge finding not-a-sha\nx')"
check "ROUTE line with a 6-hex head (too short) -> deny" block "$(agent judge sonnet $'ROUTE: judge re-judge finding 0123ab\nx')"
check "ROUTE line with an upper-case head -> deny" block "$(agent judge sonnet $'ROUTE: judge re-judge finding 0123ABCD\nx')"
check "ROUTE re-judge trust does not rescue sonnet -> deny" block "$(agent judge sonnet $'ROUTE: judge re-judge trust 0123abcd\nx')"
check "ROUTE first non-trust does not rescue sonnet -> deny" block "$(agent judge sonnet $'ROUTE: judge first non-trust 0123abcd\nx')"
check "ROUTE re-judge finding on opus -> allow (nothing to rescue)" allow "$(agent judge opus "$DM")"
daud="$(agent judge sonnet "$DM" | bash "$HOOK" 2>&1 >/dev/null)"
case "$daud" in
    "agent-model-delta-judge: "*0123abcd*) ok "a delta judge on sonnet echoes its head on stderr" ;;
    *) bad "no audit line for a delta judge - got: $daud" ;;
esac
silent "ROUTE re-judge finding with nothing to override (opus, judge) -> no output" "$(agent judge opus "$DM"$'\n'"$JBL")"

echo "== the retired DELTA-JUDGE and ESCALATION lines count for nothing =="
LDM=$'re-judge the later push\nDELTA-JUDGE: 0123abcd'
LDM40=$'re-judge the later push\nDELTA-JUDGE: 2f3d9f2eaac380825975e21b932e576bf9d32c7b'
check "judge + sonnet + DELTA-JUDGE line -> deny (retired)" block "$(agent judge sonnet "$LDM")"
check "judge-ro + sonnet + DELTA-JUDGE line -> deny (retired)" block "$(agent judge-ro sonnet "$LDM")"
check "judge + claude-sonnet-5-5 + 40-hex DELTA-JUDGE line -> deny (retired)" block "$(agent judge claude-sonnet-5-5 "$LDM40")"
check "judge + sonnet + DELTA-JUDGE line and a ROUTE line second -> deny" block "$(agent judge sonnet "$LDM"$'\nROUTE: judge re-judge finding 0123abcd')"
check "judge + sonnet + ESCALATION line -> deny (retired)" block "$(agent judge sonnet "$LEGACY_ESC")"
check "judge-ro + sonnet + ESCALATION line -> deny (retired)" block "$(agent judge-ro sonnet "$LEGACY_ESC")"
check "judge + fable + ESCALATION line -> deny (retired)" block "$(agent judge fable "$LEGACY_ESC")"
check "judge + opus + ESCALATION line -> allow (opus is the judge tier)" allow "$(agent judge opus "$LEGACY_ESC")"
check "judge + sonnet + ESCALATION and a REASON line -> allow (the REASON counts)" allow "$(agent judge sonnet "$LEGACY_ESC"$'\nREASON: needs taste on one verdict')"
ldeny="$(printf '%s' "$(agent judge sonnet "$LDM")" | bash "$HOOK" 2>&1 >/dev/null)"
case "$ldeny" in
    *"ROUTE: judge re-judge finding <head sha>"*"DELTA-JUDGE and ESCALATION lines are retired"*) ok "a DELTA-JUDGE deny names the ROUTE form and says the line is retired" ;;
    *) bad "a DELTA-JUDGE deny does not name the ROUTE form - got: $ldeny" ;;
esac

echo "== a refusal names the dispatch that passes =="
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
needs "full judge on sonnet -> text names the ROUTE re-judge rule and its limits" "$ftxt" \
    "ROUTE: judge re-judge finding <head sha>" "a delta that delta-class.sh prints as trust keep Opus" \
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
check "spec critic on judge + sonnet + ROUTE re-judge finding -> deny (a critic is no delta judge)" block \
    "$(described 'Spec critic r1' "$(agent judge sonnet "$DM")")"
check "spec critic on general-purpose + sonnet -> allow" allow "$(described 'Spec critic round 2 PROJ-1' "$(agent general-purpose sonnet 'x')")"
check "spec closure check on general-purpose + haiku -> allow" allow "$(described 'Spec closure check round 6' "$(agent general-purpose haiku 'x')")"
ctxt="$(deny_text "$(described 'Spec critic round 2 PROJ-1' "$(agent judge opus 'x')")")"
needs "a critic on judge + opus -> text names general-purpose, sonnet, high effort and the bypass" "$ctxt" \
    "subagent_type: general-purpose" "model: sonnet" "high effort" "ROUTE: critic-spec" "REASON: <why>" "minerva"
case "$ctxt" in
    *"Fable is retired"*) bad "a critic refusal must not carry the Fable judge preamble - got: $ctxt" ;;
    *) ok "a critic refusal carries no Fable judge preamble" ;;
esac
check "spec critic on judge + opus + a reason -> allow" allow \
    "$(described 'Spec critic r1' "$(agent judge opus "$MARK")")"
caud="$(described 'Spec critic r1' "$(agent judge opus "$MARK")" | bash "$HOOK" 2>&1 >/dev/null)"
case "$caud" in
    "agent-model-reason: "*critic*"REASON reason: one hard call"*) ok "a bypassed critic echoes its reason on stderr" ;;
    *) bad "no audit line for a bypassed critic - got: $caud" ;;
esac
check "spec critic on judge + opus + placeholder REASON -> deny" block \
    "$(described 'Spec critic r1' "$(agent judge opus $'x\nREASON: n/a')")"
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
echo "== the deny remedy passes BOTH model guards =="
SUBGUARD="$HOOKS/guard-subagent-model.sh"
RL="$(mktemp -d -t guard-agent-model-rl.XXXXXX)" || { echo "failed to create temporary directory" >&2; exit 1; }
export HIMMEL_ROUTE_LEDGER="$RL/route-ledger.jsonl"
unset ROUTE_GUARD_OK HIMMEL_ROUTE_EFFORT_FIELD HIMMEL_ROUTE_TRUST HIMMEL_ROUTE_CLASS HIMMEL_ROUTE_TICKET HIMMEL_ROUTE_LEG
both() {
    local rc1 rc2 got
    printf '%s' "$3" | bash "$HOOK" >/dev/null 2>&1; rc1=$?
    printf '%s' "$3" | env -u SUBAGENT_MODEL_OK -u ROUTE_GUARD_OK bash "$SUBGUARD" >/dev/null 2>&1; rc2=$?
    if [ "$rc1" = 0 ] && [ "$rc2" = 0 ]; then got=allow; else got=block; fi
    if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 - expected $2 got $got (agent-model rc=$rc1, subagent-model rc=$rc2)"; fi
}
subonly() {
    local rc1 rc2
    printf '%s' "$2" | bash "$HOOK" >/dev/null 2>&1; rc1=$?
    printf '%s' "$2" | env -u SUBAGENT_MODEL_OK -u ROUTE_GUARD_OK bash "$SUBGUARD" >/dev/null 2>&1; rc2=$?
    if [ "$rc1" = 0 ] && [ "$rc2" = 2 ]; then ok "$1"; else bad "$1 - agent-model rc=$rc1 (want 0), subagent-model rc=$rc2 (want 2)"; fi
}
jdeny="$(deny_text "$(agent judge-ro sonnet 'x')")"
needs "a refused judge-ro override names judge-ro and the judge family" "$jdeny" "'judge-ro' dispatch" "the judge family: judge, judge-ro"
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
both "judge-ro + opus (the judge remedy) -> both guards allow" allow "$(agent judge-ro opus $'x\nJUDGE-BRIEF: 0123456789abcdef')"
both "judge + opus (the judge remedy) -> both guards allow" allow "$(agent judge opus 'x')"
both "general-purpose + sonnet opening ROUTE: research -> both guards allow" allow "$(agent general-purpose sonnet $'ROUTE: research\nx')"
both "the same sonnet call with no ROUTE line -> refused" block "$(agent general-purpose sonnet 'x')"
HC=$'ROUTE: hard-call tier-line:operator-ruling: one hard call, needs taste\nREASON: one hard call, needs taste'
both "general-purpose + fable + ROUTE hard-call + REASON (the one-call remedy) -> both guards allow" allow "$(agent general-purpose fable "$HC")"
both "the same fable call with no ROUTE line and no reason -> refused" block "$(agent general-purpose fable 'x')"
subonly "an untyped Opus call with no ROUTE line is denied once, by guard-subagent-model.sh only" "$(agent '' opus 'x')"
both "a call opening ROUTE: audit on opus at medium passes both hooks" allow "$(agent_e general-purpose opus medium $'ROUTE: audit\nx')"
subonly "the same ROUTE: audit call on opus at high is refused by guard-subagent-model.sh only" "$(agent_e general-purpose opus high $'ROUTE: audit\nx')"
both "a console-judge call with no ROUTE line passes both hooks on opus" allow "$(agent console-judge opus 'x')"
both "a console-judge call on sonnet is still refused: guard-agent-model.sh keeps its judge pin" block "$(agent console-judge sonnet 'x')"
both "judge-ro + sonnet + ROUTE re-judge finding (finding delta) -> both guards allow" allow "$(agent judge-ro sonnet "$DM40")"
both "judge-ro + sonnet + the retired DELTA-JUDGE line -> refused" block "$(agent judge-ro sonnet "$LDM40")"
both "judge-ro + no model (the old remedy) -> refused" block "$(agent judge-ro '' 'x')"
both "general-purpose + no model -> refused" block "$(agent general-purpose '' 'x')"
both "judge-ro + sonnet, no marker (unauthorized delta) -> refused" block "$(agent judge-ro sonnet 'x')"
both "judge-ro + fable + placeholder REASON -> refused" block "$(agent judge-ro fable $'x\nREASON: n/a')"
both "judge-ro + fable + the retired ESCALATION line -> refused" block "$(agent judge-ro fable "$LEGACY_ESC")"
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
jbwarn "judge-ro + sonnet + ROUTE re-judge finding, no JUDGE-BRIEF line -> warn only" "$(agent judge-ro sonnet "$DM40")"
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
check "non-string prompt on a judge off opus -> deny" block '{"tool_name":"Agent","tool_input":{"subagent_type":"judge","model":"fable","prompt":7}}'

echo "== reason quality (shipped table) =="
reasoned() { agent judge sonnet "do the review"$'\n'"REASON: $1"; }
check "reason 'test' (placeholder) -> deny" block "$(reasoned 'test')"
check "reason 'N/A.' (placeholder, punctuation) -> deny" block "$(reasoned 'N/A.')"
check "reason 'not applicable' (placeholder over min length) -> deny" block "$(reasoned 'not applicable')"
check "reason '----------' (no words) -> deny" block "$(reasoned '----------')"
check "reason '<why>' copied from the docs -> deny" block "$(reasoned '<why> it is needed')"
check "reason 'x x x x x x' (no two words) -> deny" block "$(reasoned 'x x x x x x')"
check "reason 'reason reason reason' (one word) -> deny" block "$(reasoned 'reason reason reason')"
check "reason 'hard call' (9 chars, under min) -> deny" block "$(reasoned 'hard call')"
check "reason 'hard call!' (10 chars) -> allow" allow "$(reasoned 'hard call!')"
check "a reason inside a code fence -> deny" block "$(agent judge sonnet $'x\n```\nREASON: needs a second reading\n```')"
check "a reason mid-line -> deny" block "$(agent judge sonnet 'please note REASON: needs a second reading')"
check "weak line then a real line -> allow" allow \
    "$(agent judge sonnet $'x\nREASON: test\nREASON: needs taste on one verdict')"
check "a legacy brief Reason line -> allow" allow "$(agent judge sonnet $'x\n> **Reason:** needs taste on one verdict')"
check "a legacy brief Tier line -> allow" allow "$(agent judge sonnet $'x\n> **Tier:** opus \xe2\x80\x94 design: needs a second reading')"
check "judge + sonnet + placeholder REASON -> deny" block "$(agent judge sonnet $'x\nREASON: n/a')"
out="$(reasoned 'test' | bash "$HOOK" 2>&1 >/dev/null)"
case "$out" in
    *"not counted (placeholder)"*) ok "weak-reason deny explains why" ;;
    *) bad "weak-reason deny does not explain why - got: $out" ;;
esac

echo "== a reason-backed override is echoed for audit; nothing else is =="
aud="$(agent judge sonnet "$MARK" | bash "$HOOK" 2>&1 >/dev/null)"
case "$aud" in
    "agent-model-reason: "*"one hard call, needs taste"*) ok "a reasoned judge override echoes its reason on stderr" ;;
    *) bad "no audit line for a reasoned override - got: $aud" ;;
esac
silent "reason with nothing to override (opus, judge) -> no output" "$(agent judge opus "$MARK"$'\n'"$JBL")"
silent "reason with no model -> no output" "$(agent general-purpose '' "$MARK")"

echo "== the reason rules are DATA (routing-table.json reason_rules) =="
POLICY="$HOOKS/../guardrails/agent-model-policy.json"
TABLE="$HOOKS/../lanes/routing-table.json"
if jq -e '(has("blocked_model_patterns") or has("min_reason_chars") or has("placeholder_reasons")) | not' "$POLICY" >/dev/null 2>&1; then
    ok "the policy file no longer carries the block or reason keys"
else
    bad "the policy file still carries a moved key: $POLICY"
fi
if jq -e '.reason_rules | (.min_reason_chars | type == "number") and (.placeholder_reasons | type == "array")' "$TABLE" >/dev/null 2>&1; then
    ok "the shipped table carries the reason rules"
else
    bad "the shipped table lacks reason_rules: $TABLE"
fi

echo "== closure helpers: closure-writer is Sonnet only, closure-critic is Sonnet with an Opus rescue =="
CCMARK=$'CLOSURE-CHECK KEY-1 spec r7 0123456789ab\nREASON: one hard call, the plan has a cross-section regression'
CCWEAK=$'check it\nREASON: n/a'
check "closure-writer on opus, no reason -> deny" block "$(agent closure-writer opus 'x')"
check "closure-writer on claude-opus-5-5 -> deny" block "$(agent closure-writer claude-opus-5-5 'x')"
check "closure-writer on opus[1m] -> deny" block "$(agent closure-writer 'opus[1m]' 'x')"
check "closure-writer on haiku, no reason -> deny" block "$(agent closure-writer haiku 'x')"
check "closure-writer on opus with a reason -> allow (G4)" allow "$(agent closure-writer opus "$CCMARK")"
check "closure-writer on fable with a reason -> allow" allow "$(agent closure-writer fable "$CCMARK")"
check "closure-writer on opus with a placeholder reason -> deny" block "$(agent closure-writer opus "$CCWEAK")"
check "closure-writer on sonnet -> allow" allow "$(agent closure-writer sonnet 'x')"
check "closure-writer on claude-sonnet-5-5 -> allow" allow "$(agent closure-writer claude-sonnet-5-5 'x')"
check "closure-writer with no model -> allow (guard-subagent-model.sh owns that refusal)" allow "$(agent closure-writer '' 'x')"
silent "closure-writer on sonnet -> no output" "$(agent closure-writer sonnet 'x')"
check "closure-critic on opus, no reason -> deny" block "$(agent closure-critic opus 'x')"
check "closure-critic on opus, placeholder reason -> deny" block "$(agent closure-critic opus "$CCWEAK")"
check "closure-critic on opus, usable reason -> allow" allow "$(agent closure-critic opus "$CCMARK")"
check "closure-critic on claude-opus-5-5, usable reason -> allow" allow "$(agent closure-critic claude-opus-5-5 "$CCMARK")"
check "closure-critic on haiku with a reason -> allow" allow "$(agent closure-critic haiku "$CCMARK")"
check "closure-critic on fable with a reason -> allow" allow "$(agent closure-critic fable "$CCMARK")"
check "closure-critic on sonnet -> allow" allow "$(agent closure-critic sonnet 'x')"
check "closure-critic with no model -> allow (guard-subagent-model.sh owns that refusal)" allow "$(agent closure-critic '' 'x')"
silent "closure-critic on sonnet -> no output" "$(agent closure-critic sonnet 'x')"
silent "closure-critic on sonnet at its own frontmatter effort (high) -> no output" \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"closure-critic",model:"sonnet",effort:"high",description:"d",prompt:"x"}}')"
cc_err="$(agent closure-critic opus "$CCMARK" | bash "$HOOK" 2>&1 >/dev/null)"
case "$cc_err" in
    *"agent-model-reason"*"closure-critic"*"REASON reason: one hard call, the plan has a cross-section regression"*) ok "a rescued closure-critic echoes its reason on stderr" ;;
    *) bad "a rescued closure-critic echoes nothing auditable - got: $cc_err" ;;
esac
cw_reason="$(deny_text "$(agent closure-writer opus 'x')")"
case "$cw_reason" in
    *"model: sonnet"*"REASON: <why>"*) ok "the closure-writer deny names model: sonnet and the REASON line" ;;
    *) bad "the closure-writer deny lacks them - got: $cw_reason" ;;
esac
cc_reason="$(deny_text "$(agent closure-critic opus 'x')")"
case "$cc_reason" in
    *"model: sonnet"*"REASON: <why>"*) ok "the closure-critic deny names model: sonnet and the REASON line" ;;
    *) bad "the closure-critic deny lacks them - got: $cc_reason" ;;
esac
check "judge-ro described as a closure check, no REASON line -> still deny (decision 1606)" block \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"judge-ro",model:"opus",description:"closure check of the spec",prompt:"x"}}')"
check "judge described as a closure check, no REASON line -> still deny (decision 1606)" block \
    "$(jq -cn '{tool_name:"Agent",tool_input:{subagent_type:"judge",model:"opus",description:"closure round 7 critic",prompt:"x"}}')"
check "judge-ro on a CLOSURE-CHECK prompt line, no REASON line -> still deny (decision 1606)" block \
    "$(agent judge-ro opus $'CLOSURE-CHECK KEY-1 plan r7 0123456789ab\nreview it')"
check "a name that only contains closure-writer is not the pinned type" allow "$(agent my-closure-writer opus 'x')"

SB="$(mktemp -d -t guard-agent-model-sb.XXXXXX)" || { echo "failed to create temporary directory" >&2; exit 1; }
trap 'rm -rf "$TC" "$TC.chief-gp.md" "$SB" "$RL"' EXIT
mkdir -p "$SB/hooks" "$SB/lanes"
cp "$HOOK" "$SB/hooks/guard-agent-model.sh"
SHIPPED_HOOK="$HOOK"; HOOK="$SB/hooks/guard-agent-model.sh"
tabset() { printf '%s' "$1" > "$SB/lanes/routing-table.json"; }
JR="$(agent judge sonnet $'x\nREASON: needs taste')"
tabset '{"reason_rules":{"min_reason_chars":10,"placeholder_reasons":["needs taste"]}}'
check "the table's placeholder list is honoured" block "$JR"
tabset '{"reason_rules":{"min_reason_chars":40,"placeholder_reasons":[]}}'
check "the table's min_reason_chars is honoured (40)" block "$JR"
tabset '{"reason_rules":{"min_reason_chars":10,"placeholder_reasons":[]}}'
check "control: the same reason passes under the plain rules" allow "$JR"
tabset '{not json'
check "malformed table -> allow (fail-open)" allow "$(agent judge sonnet 'x')"
rm -f "$SB/lanes/routing-table.json"
check "missing table -> allow (fail-open)" allow "$(agent judge sonnet 'x')"
HOOK="$SHIPPED_HOOK"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
