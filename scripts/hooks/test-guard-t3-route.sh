#!/usr/bin/env bash
# test-guard-t3-route.sh — the T3 route check (guard-t3-route.sh): an off-route
# or no-model T3 launch is refused (invariant I1), the routed launch passes, the
# check never rewrites a call and allows when it cannot run (I8), the bypass is
# recorded, and a delegate_task role is cross-checked with the stated kind.
# Every row runs against a temporary route ledger.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HERE/guard-t3-route.sh"
TMP=$(mktemp -d -t guard-t3-route.XXXXXX) || { echo "ERR mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export HOME="$TMP/home"
mkdir -p "$HOME"
unset ROUTE_GUARD_OK HIMMEL_USAGE_STORE HIMMEL_ROUTE_TICKET HIMMEL_ROUTE_LEG HIMMEL_ROUTE_TRUST HIMMEL_ROUTE_CLASS 2>/dev/null || true

FAILED=0 PASSED=0
pass() { PASSED=$((PASSED + 1)); echo "PASS $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL $1"; }

T=mcp__t3-code__
OUT="$TMP/out" ERR="$TMP/err"

run() {
    local label="$1" want="$2" needle="$3" payload="$4" rc
    shift 4
    printf '%s' "$payload" >"$TMP/payload.json"
    env "$@" bash "$HOOK" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
    rc=$?
    if [ "$rc" != "$want" ]; then fail "$label (rc $rc, wanted $want; stderr: $(head -c 400 "$ERR"))"; return; fi
    if [ "$needle" != - ] && ! grep -qF -- "$needle" "$ERR"; then fail "$label (stderr lacks: $needle; got: $(head -c 400 "$ERR"))"; return; fi
    if grep -q 'updatedInput' "$OUT"; then fail "$label (the hook rewrote the call)"; return; fi
    pass "$label"
}

launch() {
    local ms knob="${5:-effort}"
    if [ -n "$2" ]; then
        ms=',"modelSelection":{"instanceId":"'"${4:-claudeAgent}"'","model":"'"$2"'"'
        [ -z "$3" ] || ms="$ms"',"options":[{"id":"'"$knob"'","value":"'"$3"'"}]'
        ms="$ms}"
    else
        ms=""
    fi
    printf '{"session_id":"sess-a","tool_use_id":"toolu_1","tool_name":"%st3_thread_launch","tool_input":{"title":"Work","message":"%s\\nbody"%s}}' "$T" "$1" "$ms"
}

rows() { jq -c "select($1)" "$HIMMEL_ROUTE_LEDGER" 2>/dev/null | wc -l | tr -d ' '; }
expect() {
    local label="$1"
    shift
    if "$@"; then pass "$label"; else fail "$label"; fi
}

run "I1 off-route model: a build thread on Opus is refused, naming the route" 2 "modelSelection.model claude-sonnet-5-5 and the effort option high" \
    "$(launch 'ROUTE: build' claude-opus-5-5 high)"
run "I1 off-route model: a design thread on Sonnet is refused, naming the route" 2 "the route is model claude-opus-5-5 at effort high" \
    "$(launch 'ROUTE: design' claude-sonnet-5-5 high)"
run "I1 off-route effort: a build thread on Sonnet at xhigh is refused" 2 "effort xhigh" \
    "$(launch 'ROUTE: build' claude-sonnet-5-5 xhigh)"
run "I1 no model: a launch that names no model is refused" 2 "names no model" \
    "$(launch 'ROUTE: build' '' '')"
run "I1 no effort: a Claude launch with no effort is refused" 2 "with no effort" \
    "$(launch 'ROUTE: build' claude-sonnet-5-5 '')"
run "I1 no route: a launch with no ROUTE line is refused" 2 "has no route" \
    "$(launch 'Follow the brief' claude-sonnet-5-5 high)"
run "I1 unknown kind: a ROUTE line naming no kind the table has is refused" 2 "unknown-kind" \
    "$(launch 'ROUTE: nonsense' claude-sonnet-5-5 high)"
run "I8 the refusal names the bypass" 2 "ROUTE_GUARD_OK=1" "$(launch 'ROUTE: build' claude-opus-5-5 high)"
if grep -q '"permissionDecision":"deny"' "$OUT"; then pass "I8 the refusal is a JSON deny"; else fail "I8 the refusal is a JSON deny"; fi
expect "a refused launch leaves a t3-launch row" [ "$(rows '.event == "t3-launch" and .outcome == "refused"')" -ge 6 ]

: >"$HIMMEL_ROUTE_LEDGER"
run "control: a build thread on Sonnet at high passes" 0 - "$(launch 'ROUTE: build' claude-sonnet-5-5 high)"
run "control: a design thread on Opus at high passes" 0 - "$(launch 'ROUTE: design' claude-opus-5-5 high)"
run "control: an object-shaped effort option is read" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"claudeAgent","model":"claude-sonnet-5-5","options":{"effort":"high"}}}}'
expect "an allowed launch is recorded with its kind, model and launching session" \
    [ "$(rows '.event == "t3-launch" and .outcome == "allowed" and .session == "sess-a" and .asked.kind == "design" and .asked.model == "claude-opus-5-5"')" = 1 ]
expect "allowed launches leave no blank line in the ledger" [ "$(grep -c '^$' "$HIMMEL_ROUTE_LEDGER")" = 0 ]
if grep -q '"prompt\|body' "$HIMMEL_ROUTE_LEDGER"; then fail "the ledger holds no prompt text"; else pass "the ledger holds no prompt text"; fi

run "codex routed: a build thread on gpt-6.2-sol at high passes" 0 - "$(launch 'ROUTE: build' gpt-6.2-sol high codex reasoningEffort)"
run "codex routed: caller metadata supplies the implicit provider for a valid build" 0 - \
    '{"model":"gpt-6.2-sol","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"high"}]}}}'
run "codex over-tiered: a build thread on gpt-6.2-astra is refused" 2 "gpt-6.3-astra" "$(launch 'ROUTE: build' gpt-6.2-astra high codex reasoningEffort)"
run "codex persistent: a spec thread on gpt-6.3-astra at persistent passes" 0 - "$(launch 'ROUTE: spec' gpt-6.3-astra persistent codex reasoningEffort)"
run "codex persistent: a spec thread on gpt-6.2-sol at persistent is refused" 2 "persistent" "$(launch 'ROUTE: spec' gpt-6.2-sol persistent codex reasoningEffort)"
run "codex kind-bounded: gpt-6.1-terra on build is refused" 2 "ui-implement, browser-check" "$(launch 'ROUTE: build' gpt-6.1-terra high codex reasoningEffort)"
run "codex kind-bounded: gpt-6.1-terra on ui-implement passes" 0 - "$(launch 'ROUTE: ui-implement' gpt-6.1-terra medium codex reasoningEffort)"
run "Codex requires its own option even if another knob names high" 2 "reasoningEffort" "$(launch 'ROUTE: build' gpt-6.2-sol high codex thought_level)"
run "Gemini objects require the Antigravity knob" 2 "thought_level" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: design","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":{"reasoningEffort":"high"}}}}'
run "codex no effort: a codex thread with no reasoningEffort is refused" 2 "with no effort" "$(launch 'ROUTE: build' gpt-6.2-sol '' codex reasoningEffort)"
run "codex no route: a codex thread with no ROUTE line is refused" 2 "has no route" "$(launch 'Do the work' gpt-6.2-sol high codex reasoningEffort)"
run "codex no model: a codex thread with no model is refused" 2 "names no model" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"codex"}}}'
run "codex unknown kind: a codex thread naming an unknown kind is refused" 2 "unknown-kind" "$(launch 'ROUTE: nonsense' gpt-6.2-sol high codex reasoningEffort)"
run "antigravity routed: design on gemini-4-neon at high passes" 0 - "$(launch 'ROUTE: design' gemini-4-neon high antigravity thought_level)"
run "antigravity floor: design on gemini-4-neon at medium is refused" 2 "effort medium" "$(launch 'ROUTE: design' gemini-4-neon medium antigravity thought_level)"
run "antigravity bounded: gemini-4-hydrogen on build is refused" 2 "excluded from kind build" "$(launch 'ROUTE: build' gemini-4-hydrogen high antigravity thought_level)"
run "antigravity leaf: gemini-4-hydrogen on extract at medium passes" 0 - "$(launch 'ROUTE: extract' gemini-4-hydrogen medium antigravity thought_level)"
run "antigravity orchestrator: gemini-pro-orchestrator-argon is refused" 2 "ineligible for routed roles" "$(launch 'ROUTE: design' gemini-pro-orchestrator-argon high antigravity thought_level)"
run "antigravity retired: gemini-4-argon is refused" 2 "gemini-4-neon" "$(launch 'ROUTE: design' gemini-4-argon high antigravity thought_level)"
run "unranked external harness: grok with known ROUTE passes" 0 - "$(launch 'ROUTE: research' grok-custom '' grok)"
run "unranked external harness: grok with unknown ROUTE is refused" 2 "which the routing table does not have" "$(launch 'ROUTE: nonsense' grok-custom '' grok)"
run "operator Grok rule: gemini-4-carbon on grok is refused at provider boundary" 2 "Grok provider uses Grok models (grok-*) only, and gemini-4-carbon belongs on Antigravity" \
    "$(launch 'ROUTE: design' gemini-4-carbon high grok thought_level)"
run "operator Grok rule: composer-2.5 on grok is refused at provider boundary" 2 "Grok provider uses Grok models (grok-*) only" \
    "$(launch 'ROUTE: research' composer-2.5 '' grok)"
run "operator Grok rule: default model on grok is refused at provider boundary" 2 "Grok provider uses Grok models (grok-*) only" \
    "$(launch 'ROUTE: research' default '' grok)"
run "operator Grok rule: claude-opus-5-5 on grok is refused at provider boundary" 2 "Grok provider uses Grok models (grok-*) only" \
    "$(launch 'ROUTE: design' claude-opus-5-5 high grok effort)"
run "operator Carbon rule: gemini-4-carbon on cursor is refused" 2 "Antigravity" \
    "$(launch 'ROUTE: design' gemini-4-carbon high cursor thought_level)"
run "operator Carbon rule: gemini-4-carbon on codex is refused" 2 "Antigravity" \
    "$(launch 'ROUTE: design' gemini-4-carbon high codex thought_level)"
run "operator Carbon rule: gemini-4-carbon on antigravity passes" 0 - \
    "$(launch 'ROUTE: design' gemini-4-carbon high antigravity thought_level)"
run "operator Carbon rule: gemini-4-carbon via modelSelection.provider agy passes" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: design","modelSelection":{"provider":"agy","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "provider conflict: instanceId grok with provider antigravity is refused" 2 "conflicting target instance" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: design","modelSelection":{"instanceId":"grok","provider":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: modelSelection.provider antigravity with unranked claude-opus-5-5 is refused" 2 "gemini-4-neon" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: design","modelSelection":{"provider":"antigravity","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: delegate_task driverKind antigravity with unranked claude-opus-5-5 is refused" 2 "gemini-4-neon" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"design","target":{"driverKind":"antigravity","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: inherited Antigravity caller omitting providerInstanceId refuses claude-opus-5-5" 2 "gemini-4-neon" \
    '{"caller_harness":"antigravity","caller_instance":"antigravity","tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"design","target":{"model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: inherited Codex caller omitting providerInstanceId refuses claude-sonnet-5-5" 2 "Claude models run on Claude" \
    '{"himmel_lane":"codex","tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"implementation","target":{"model":"claude-sonnet-5-5","options":[{"id":"effort","value":"high"}]}}}'
mkdir -p "$TMP/t3cfg/userdata"
printf '{"providerInstances":{"teamAgy":{"driver":"antigravity"},"teamGrok":{"driver":"grok"},"teamCodex":{"driver":"codex"},"claudeWorker":{"driver":"claudeAgent"}}}\n' >"$TMP/t3cfg/userdata/settings.json"
run "CR2: custom providerInstances driver antigravity refuses unranked claude-opus-5-5" 2 "gemini-4-neon" \
    "$(launch 'ROUTE: design' claude-opus-5-5 high teamAgy thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver antigravity admits Carbon on design" 0 - \
    "$(launch 'ROUTE: design' gemini-4-carbon high teamAgy thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver grok refuses Carbon" 2 "Grok provider uses Grok models (grok-*) only" \
    "$(launch 'ROUTE: design' gemini-4-carbon high teamGrok thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver codex admits gpt-6.2-sol on build" 0 - \
    "$(launch 'ROUTE: build' gpt-6.2-sol high teamCodex reasoningEffort)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom camelCase claudeWorker in providerInstances resolves via driver claudeAgent" 0 - \
    "$(launch 'ROUTE: build' claude-sonnet-5-5 high claudeWorker effort)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: unconfigured camelCase claudeWorker without settings entry is refused" 2 "claudeWorker" \
    "$(launch 'ROUTE: build' claude-sonnet-5-5 high claudeWorker effort)"

run "CR4: HIMMEL_ROUTE_TRUST=yes refuses leaf Hydrogen on extract" 2 "leaf" \
    "$(launch 'ROUTE: extract' gemini-4-hydrogen medium antigravity thought_level)" HIMMEL_ROUTE_TRUST=yes
run "CR4: HIMMEL_ROUTE_CLASS=salus refuses leaf Luna on extract" 2 "leaf" \
    "$(launch 'ROUTE: extract' gpt-6-luna medium codex reasoningEffort)" HIMMEL_ROUTE_CLASS=salus
mkdir -p "$TMP/vault-fx/.obsidian" "$TMP/vault-fx/notes"
run "CR4: payload cwd under .obsidian vault refuses leaf Hydrogen on extract" 2 "leaf" \
    '{"cwd":"'"$TMP"'/vault-fx/notes","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: extract","modelSelection":{"instanceId":"antigravity","model":"gemini-4-hydrogen","options":[{"id":"thought_level","value":"medium"}]}}}'
STEP_EV="$TMP/failed-check.log"
printf 'ticket: PROJ-77\nleg: N1\nFAIL check\n' >"$STEP_EV"
run "CR4: +1 step-up succeeds when HIMMEL_ROUTE_TICKET and HIMMEL_ROUTE_LEG are forwarded" 0 - \
    "$(launch "ROUTE: research +1 evidence:$STEP_EV" claude-sonnet-5-5 high)" HIMMEL_ROUTE_TICKET=PROJ-77 HIMMEL_ROUTE_LEG=N1
run "CR4: +1 step-up fails without HIMMEL_ROUTE_TICKET and HIMMEL_ROUTE_LEG" 2 "no-authority" \
    "$(launch "ROUTE: research +1 evidence:$STEP_EV" claude-sonnet-5-5 high)"

AGY_TP_LEAF="$TMP/agy-leaf.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: ticket-audit\\ncheck tickets</USER_REQUEST>"}\n' >"$AGY_TP_LEAF"
AGY_TP_STD="$TMP/agy-std.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: research\\nsurvey repo</USER_REQUEST>"}\n' >"$AGY_TP_STD"
AGY_TP_STEP="$TMP/agy-step.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: extract +1 evidence:/x\\nstepped</USER_REQUEST>"}\n' >"$AGY_TP_STEP"
run "CR6: medium Hydrogen on leaf ROUTE ticket-audit in transcript_path is refused" 2 "leaf helpers never delegate" \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","transcript_path":"'"$AGY_TP_LEAF"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Hydrogen on standard ROUTE research in transcript_path passes" 0 - \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","transcript_path":"'"$AGY_TP_STD"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Hydrogen on stepped +1 ROUTE in transcript_path passes" 0 - \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","transcript_path":"'"$AGY_TP_STEP"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Hydrogen with no ROUTE in transcript_path is not inferred as leaf" 0 - \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
AGY_TP_PREAMBLE="$TMP/agy-preamble.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>rules</t3_code_instructions>\\n\\n<user_request>\\n[T3 Code: the agent in T3 thread \\"mcp:launch:abc\\" sent this message, not the user.]\\n\\nAct as the implementation sub-agent for this task.\\n\\nROUTE: extract\\nextract items</user_request>\\n</USER_REQUEST>"}\n' >"$AGY_TP_PREAMBLE"
run "CR6: medium Hydrogen with [T3 Code: ...] sender preamble before leaf ROUTE extract is refused" 2 "leaf helpers never delegate" \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","transcript_path":"'"$AGY_TP_PREAMBLE"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
mkdir -p "$TMP/agy-logs"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>long\\n<truncated 4096 bytes>\\ntail</USER_REQUEST>","truncated_fields":["content"]}\n{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:01:00Z","content":"<USER_REQUEST>\\nROUTE: research\\nlater message</USER_REQUEST>"}\n' >"$TMP/agy-logs/transcript.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>long</t3_code_instructions>\\n\\n<user_request>\\n[T3 Code: the agent in T3 thread \\"mcp:launch:abc\\" sent this message, not the user.]\\n\\nROUTE: extract\\nfull prompt</user_request>\\n</USER_REQUEST>"}\n' >"$TMP/agy-logs/transcript_full.jsonl"
run "CR6: medium Hydrogen recovers leaf ROUTE extract from sibling transcript_full.jsonl when transcript.jsonl is middle-truncated" 2 "leaf helpers never delegate" \
    '{"caller_model":"gemini-4-hydrogen-tiered-medium","transcript_path":"'"$TMP/agy-logs/transcript.jsonl"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
CX_TP_LUNA="$TMP/cx-luna.jsonl"
printf '{"timestamp":"2026-12-03T00:00:00Z","type":"session_meta","payload":{"id":"cx-1"}}\n{"timestamp":"2026-12-03T00:00:01Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6-luna","effort":"medium"}}\n' >"$CX_TP_LUNA"
run "CR6: Codex turn_context gpt-6-luna in transcript_path is refused on T3 launch" 2 "leaf helpers never delegate" \
    '{"transcript_path":"'"$CX_TP_LUNA"'","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}}'
run "CR6: Codex pre-tool-use top-level model gpt-6-luna is refused on spawn_agent" 2 "leaf helpers never delegate" \
    '{"model":"gpt-6-luna","tool_name":"spawn_agent","tool_input":{"message":"do subtask"}}'
run "CR6: Codex pre-tool-use top-level model gpt-6.2-sol passes on spawn_agent" 0 - \
    '{"model":"gpt-6.2-sol","tool_name":"spawn_agent","tool_input":{"message":"do subtask"}}'
CL_TP_HAIKU="$TMP/cl-haiku.jsonl"
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-haiku-5-5-20251001","content":[{"type":"text","text":"hi"}]}}\n' >"$CL_TP_HAIKU"
run "CR6: Claude assistant model claude-haiku-5-5 in transcript_path is refused on Agent" 2 "leaf helpers never delegate" \
    '{"transcript_path":"'"$CL_TP_HAIKU"'","tool_name":"Agent","tool_input":{"prompt":"ROUTE: research\nx","model":"sonnet"}}'
run "a chief-shaped kind the table does not have is refused, not exempted" 2 "unknown-kind" "$(launch 'ROUTE: chief-anything' claude-fable-5-2 high)"
run "1802: a chief thread on Fable passes" 0 - "$(launch 'ROUTE: chief' claude-fable-5-2 high)"
run "a native chief thread on Fable at max is refused" 2 "effort max" "$(launch 'ROUTE: chief' claude-fable-5-2 max)"
run "a native chief thread on Opus at persistent is refused" 2 "effort persistent" "$(launch 'ROUTE: chief' claude-opus-5-5 persistent)"
run "1802: a chief thread on codex gpt-6.2-sol at high passes" 0 - "$(launch 'ROUTE: chief' gpt-6.2-sol high codex reasoningEffort)"
run "1802: a chief thread on codex gpt-6.2-sol at medium is refused" 2 "effort medium" "$(launch 'ROUTE: chief' gpt-6.2-sol medium codex reasoningEffort)"
run "1802: a chief thread on antigravity_chief gemini-4-carbon at medium passes" 0 - "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity_chief thought_level)"
run "1802: a chief thread on antigravity_chief gemini-4-carbon at low is refused" 2 "effort low" "$(launch 'ROUTE: chief' gemini-4-carbon low antigravity_chief thought_level)"
run "1802: a chief thread on the bare antigravity instance is refused" 2 "chief-instance" "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity thought_level)"
run "1802: a chief thread on antigravity_worker is refused" 2 "chief-instance" "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity_worker thought_level)"
run "antigravity_chief takes no implement thread" 2 "chief-only-instance" "$(launch 'ROUTE: implement' gemini-4-hydrogen medium antigravity_chief thought_level)"
run "1802: a chief thread on claude-sonnet-5-5 is refused" 2 "opus" "$(launch 'ROUTE: chief' claude-sonnet-5-5 high)"
run "leaf caller: HIMMEL_SESSION_CLASS=leaf is refused from delegating" 2 "leaf helpers never delegate" \
    "$(launch 'ROUTE: research' claude-sonnet-5-5 medium)" HIMMEL_SESSION_CLASS=leaf
run "leaf caller: Antigravity gemini-4-hydrogen-tiered-low caller is refused" 2 "leaf helpers never delegate" \
    '{"caller_model":"gemini-4-hydrogen-tiered-low","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "standard caller: Antigravity gemini-4-hydrogen-tiered-high caller passes" 0 - \
    '{"caller_model":"gemini-4-hydrogen-tiered-high","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'

run "delegate_task routed: Sonnet at high for a build with role implementation passes" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build\ngo","role":"implementation","target":{"providerInstanceId":"claudeAgent","model":"claude-sonnet-5-5","options":{"effort":"high"}}}}'
run "delegate_task off-route: Opus for a build is refused" 2 "rule W2" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"implementation","target":{"model":"claude-opus-5-5","options":{"effort":"high"}}}}'
run "N4: kind build with role design is refused" 2 "takes role implementation" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"design","target":{"model":"claude-sonnet-5-5","options":{"effort":"high"}}}}'
run "N4: kind design with role implementation is refused" 2 "takes role design or review" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"implementation","target":{"model":"claude-opus-5-5","options":{"effort":"high"}}}}'
run "N4 control: kind audit with role review passes" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: audit","role":"review","target":{"model":"claude-opus-5-5","options":{"effort":"high"}}}}'
run "N4 control: a role with no kind rule (research) is not cross-checked" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: research","role":"research","target":{"model":"claude-sonnet-5-5","options":{"effort":"medium"}}}}'
: >"$HIMMEL_ROUTE_LEDGER"
run "create_threads: one off-route thread among routed ones is refused, by its number" 2 "thread 2" \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","prompt":"ROUTE: build","target":{"model":"claude-sonnet-5-5","options":{"effort":"high"}}},{"title":"b","prompt":"ROUTE: build","target":{"model":"claude-opus-5-5","options":{"effort":"high"}}}]}}'
expect "create_threads: a refused call records none of its threads as started" [ "$(rows '.event == "t3-launch" and .outcome != "refused"')" = 0 ]
expect "create_threads: both threads of the refused call are recorded" [ "$(rows '.event == "t3-launch"')" = 2 ]
run "create_threads control: every thread routed passes" 0 - \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","prompt":"ROUTE: build","target":{"model":"claude-sonnet-5-5","options":{"effort":"high"}}},{"title":"b","prompt":"ROUTE: design","target":{"model":"claude-opus-5-5","options":{"effort":"high"}}}]}}'
run "decoy shadowing: delegate_task target instanceId/provider cannot mask providerInstanceId/driverKind grok" 2 "Grok provider uses Grok models (grok-*) only" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design\nreview","role":"design","target":{"instanceId":"antigravity","provider":"antigravity","providerInstanceId":"grok","driverKind":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "decoy shadowing: delegate_task top-level modelSelection cannot mask target grok" 2 "Grok provider uses Grok models (grok-*) only" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design\nreview","role":"design","modelSelection":{"instanceId":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]},"target":{"providerInstanceId":"grok","driverKind":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "decoy shadowing: t3_thread_launch modelSelection.providerInstanceId cannot mask inherited Antigravity caller" 2 "thought_level" \
    '{"caller_harness":"antigravity","caller_instance":"antigravity","tool_name":"'$T't3_thread_launch","tool_input":{"title":"Work","message":"ROUTE: design\nwork","modelSelection":{"providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"high"}]}}}'
run "decoy shadowing: create_threads message field cannot mask unrouted prompt" 2 "has no route" \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"Work","message":"ROUTE: research","prompt":"unrouted instructions","target":{"providerInstanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}]}}'
run "the Codex-spelled prefix is checked too" 2 "rule W2" \
    '{"tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"high"}]}}}'
run "the direct-server prefix is checked too" 2 "names no model" \
    '{"tool_name":"mcp__t3_code_direct__delegate_task","tool_input":{"task":"ROUTE: build","target":{"providerInstanceId":"claudeAgent"}}}'

: >"$HIMMEL_ROUTE_LEDGER"
run "bypass: ROUTE_GUARD_OK=1 allows an off-route launch and says so" 0 "ROUTE_GUARD_OK=1" \
    "$(launch 'ROUTE: build' claude-opus-5-5 high)" ROUTE_GUARD_OK=1
expect "bypass: route.mjs records a bypass row" [ "$(rows '.event == "bypass" and .source == "route"')" = 1 ]
expect "bypass: the launch row says bypass" [ "$(rows '.event == "t3-launch" and .outcome == "bypass"')" = 1 ]

NOBIN="$TMP/nobin"
mkdir -p "$NOBIN"
for t in jq bash cat date mkdir dirname tr awk grep sed head wc env; do
    p=$(command -v "$t") && ln -sf "$p" "$NOBIN/$t"
done
: >"$HIMMEL_ROUTE_LEDGER"
run "I8: with no node the launch is allowed" 0 "could not run" "$(launch 'ROUTE: build' claude-opus-5-5 high)" PATH="$NOBIN"
expect "I8: and an unchecked row is written" [ "$(rows '.event == "t3-launch" and .outcome == "unchecked"')" = 1 ]
cp "$HOOK" "$TMP/guard-t3-route.sh"
printf '%s' "$(launch 'ROUTE: build' claude-opus-5-5 high)" >"$TMP/payload.json"
if bash "$TMP/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR" && grep -qF "could not run" "$ERR"; then
    pass "I8: a hook copy with no router beside it allows"
else
    fail "I8: a hook copy with no router beside it allows (stderr: $(head -c 300 "$ERR"))"
fi
printf '%s' "$(launch 'ROUTE: build' gpt-6.2-sol high codex reasoningEffort)" >"$TMP/payload.json"
: >"$HIMMEL_ROUTE_LEDGER"
if bash "$TMP/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR" && grep -qF "could not run" "$ERR"; then
    pass "I8: with no router a codex launch is allowed, not refused as an unknown kind"
else
    fail "I8: with no router a codex launch is allowed, not refused as an unknown kind (stderr: $(head -c 300 "$ERR"))"
fi
expect "I8: and its row says unchecked" [ "$(rows '.event == "t3-launch" and .outcome == "unchecked"')" = 1 ]
run "I8: an unparseable payload is allowed" 0 - '{"tool_name":"'$T't3_thread_launch","tool_input":{'
run "I8: another T3 tool is not checked" 0 - '{"tool_name":"'$T't3_thread_send","tool_input":{"message":"hi"}}'
run "I8: a non-T3 tool is not checked" 0 - '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
NOJQ="$TMP/nojq"
mkdir -p "$NOJQ"
ln -sf "$(command -v bash)" "$NOJQ/bash"
ln -sf "$(command -v cat)" "$NOJQ/cat"
run "I8: with no jq the launch is allowed" 0 - "$(launch 'ROUTE: build' claude-opus-5-5 high)" PATH="$NOJQ"

echo "---"
echo "passed $PASSED, failed $FAILED"
[ "$FAILED" = 0 ]
