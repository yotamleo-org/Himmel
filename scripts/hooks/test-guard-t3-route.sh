#!/usr/bin/env bash
# test-guard-t3-route.sh — guard-t3-route.sh: off-route or incomplete launches need a REASON:, any caller may
# launch, KEEP is never lifted, a call is never rewritten, the bypass is recorded. Temporary route ledger.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HERE/guard-t3-route.sh"
TMP=$(mktemp -d -t guard-t3-route.XXXXXX) || { echo "ERR mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export HOME="$TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/no-lane-policy.json"
mkdir -p "$HOME"
unset ROUTE_GUARD_OK HIMMEL_USAGE_STORE HIMMEL_ROUTE_TICKET HIMMEL_ROUTE_LEG HIMMEL_ROUTE_TRUST HIMMEL_ROUTE_CLASS 2>/dev/null || true
export HIMMEL_ROUTE_CLASS=himmel-code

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

profile_for() {
    case "$1" in
        'ROUTE: design'* | 'ROUTE: spec'*) echo claudeAgent_worker-docs ;;
        'ROUTE: judge'*) echo claudeAgent_console-judge ;;
        'ROUTE: audit'*) echo claudeAgent_auditor ;;
        'ROUTE: ui-implement'*) echo claudeAgent_design ;;
        'ROUTE: chief') echo claudeAgent ;;
        *) echo claudeAgent_worker-impl ;;
    esac
}

launch() {
    local ms knob="${5:-effort}"
    if [ -n "$2" ]; then
        ms=',"modelSelection":{"instanceId":"'"${4:-$(profile_for "$1")}"'","model":"'"$2"'"'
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

run "I1 off-route model: a build thread on Opus is refused, naming the route" 2 "modelSelection.model claude-sonnet-5-6 and the effort option medium" \
    "$(launch 'ROUTE: build' claude-opus-5-6 medium)"
run "I1 off-route model: a design thread on Sonnet is refused, naming the route" 2 "the route is model claude-opus-5-6 at effort medium" \
    "$(launch 'ROUTE: design' claude-sonnet-5-6 medium)"
run "I1 off-route effort: a build thread on Sonnet at xhigh is refused" 2 "effort xhigh" \
    "$(launch 'ROUTE: build' claude-sonnet-5-6 xhigh)"
run "I1 no model: a launch that names no model is refused" 2 "names no model" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"claudeAgent_worker-impl"}}}'
run "I1 no effort: a Claude launch with no effort is refused" 2 "with no effort" \
    "$(launch 'ROUTE: build' claude-sonnet-5-6 '')"
run "I1 no route: a launch with no ROUTE line is refused" 2 "has no route" \
    "$(launch 'Follow the brief' claude-sonnet-5-6 medium)"
run "I1 unknown kind: a ROUTE line naming no kind the table has is refused" 2 "unknown-kind" \
    "$(launch 'ROUTE: nonsense' claude-sonnet-5-6 medium)"
run "I8 the refusal names the bypass" 2 "ROUTE_GUARD_OK=1" "$(launch 'ROUTE: build' claude-opus-5-6 medium)"
if grep -q '"permissionDecision":"deny"' "$OUT"; then pass "I8 the refusal is a JSON deny"; else fail "I8 the refusal is a JSON deny"; fi
expect "a refused launch leaves a t3-launch row" [ "$(rows '.event == "t3-launch" and .outcome == "refused"')" -ge 6 ]

: >"$HIMMEL_ROUTE_LEDGER"
run "control: a build thread on Sonnet at medium passes" 0 - "$(launch 'ROUTE: build' claude-sonnet-5-6 medium)"
run "control: a design thread on Opus at medium passes" 0 - "$(launch 'ROUTE: design' claude-opus-5-6 medium)"
run "control: an object-shaped effort option is read" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}}}'
expect "an allowed launch is recorded with its kind, model and launching session" \
    [ "$(rows '.event == "t3-launch" and .outcome == "allowed" and .session == "sess-a" and .asked.kind == "design" and .asked.model == "claude-opus-5-6"')" = 1 ]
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
run "antigravity bounded: gemini-helium on build is refused" 2 "excluded from kind build" "$(launch 'ROUTE: build' gemini-helium high antigravity thought_level)"
run "antigravity leaf: gemini-helium on extract at medium passes" 0 - "$(launch 'ROUTE: extract' gemini-helium medium antigravity thought_level)"
run "antigravity orchestrator: gemini-pro-orchestrator-argon is refused" 2 "gemini-4-carbon" "$(launch 'ROUTE: design' gemini-pro-orchestrator-argon high antigravity thought_level)"
run "antigravity retired: gemini-4-argon is refused" 2 "gemini-4-carbon" "$(launch 'ROUTE: design' gemini-4-argon high antigravity thought_level)"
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
run "CR2: modelSelection.provider antigravity admits ranked claude-opus-5-5 on design (decision 2123)" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: design","modelSelection":{"provider":"antigravity","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: delegate_task driverKind antigravity admits ranked claude-opus-5-5 on design (decision 2123)" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"design","target":{"driverKind":"antigravity","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: inherited Antigravity caller omitting providerInstanceId admits ranked claude-opus-5-5 on design" 0 - \
    '{"caller_harness":"antigravity","caller_instance":"antigravity","tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"design","target":{"model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "decision 2123: claude-opus-5-5 on antigravity is refused as a judge" 2 "Antigravity subscription judges are disabled" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: judge","modelSelection":{"provider":"antigravity","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "decision 2123: claude-sonnet-5-5 on antigravity is refused as a judge" 2 "Antigravity subscription judges are disabled" \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: judge","modelSelection":{"provider":"antigravity","model":"claude-sonnet-5-5","options":[{"id":"thought_level","value":"high"}]}}}'
run "CR2: inherited Codex caller omitting providerInstanceId refuses claude-sonnet-5-6" 2 "Claude models run on Claude" \
    '{"himmel_lane":"codex","tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"implementation","target":{"model":"claude-sonnet-5-6","options":[{"id":"effort","value":"medium"}]}}}'
mkdir -p "$TMP/t3cfg/userdata"
printf '{"providerInstances":{"teamAgy":{"driver":"antigravity"},"teamGrok":{"driver":"grok"},"teamCodex":{"driver":"codex"},"claudeWorker":{"driver":"claudeAgent"}}}\n' >"$TMP/t3cfg/userdata/settings.json"
run "CR2: custom providerInstances driver antigravity admits ranked claude-opus-5-5 on design" 0 - \
    "$(launch 'ROUTE: design' claude-opus-5-5 high teamAgy thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver antigravity admits Carbon on design" 0 - \
    "$(launch 'ROUTE: design' gemini-4-carbon high teamAgy thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver grok refuses Carbon" 2 "Grok provider uses Grok models (grok-*) only" \
    "$(launch 'ROUTE: design' gemini-4-carbon high teamGrok thought_level)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom providerInstances driver codex admits gpt-6.2-sol on build" 0 - \
    "$(launch 'ROUTE: build' gpt-6.2-sol high teamCodex reasoningEffort)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: custom camelCase claudeWorker in providerInstances resolves via driver claudeAgent" 0 - \
    "$(launch 'ROUTE: research' claude-sonnet-5-6 medium claudeWorker effort)" T3CODE_HOME="$TMP/t3cfg"
run "CR2: unconfigured camelCase claudeWorker without settings entry is refused" 2 "claudeWorker" \
    "$(launch 'ROUTE: build' claude-sonnet-5-6 medium claudeWorker effort)"

run "CR4: HIMMEL_ROUTE_TRUST=yes refuses leaf Helium on extract" 2 "leaf" \
    "$(launch 'ROUTE: extract' gemini-helium medium antigravity thought_level)" HIMMEL_ROUTE_TRUST=yes
run "CR4: HIMMEL_ROUTE_CLASS=salus refuses leaf Luna on extract" 2 "leaf" \
    "$(launch 'ROUTE: extract' gpt-6-luna medium codex reasoningEffort)" HIMMEL_ROUTE_CLASS=salus
mkdir -p "$TMP/vault-fx/.obsidian" "$TMP/vault-fx/notes"
run "CR4: a cwd under an .obsidian vault refuses leaf Helium on extract without a reason" 2 "vault or PHI session" \
    '{"cwd":"'"$TMP"'/vault-fx/notes","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: extract","modelSelection":{"instanceId":"antigravity","model":"gemini-helium","options":[{"id":"thought_level","value":"medium"}]}}}' HIMMEL_ROUTE_CLASS=
STEP_EV="$TMP/failed-check.log"
printf 'ticket: PROJ-77\nleg: N1\nFAIL check\n' >"$STEP_EV"
run "CR4: +1 step-up uses its pointer as a reason, with no HIMMEL_ROUTE_* variable" 0 - \
    "$(launch "ROUTE: research +1 evidence:$STEP_EV" claude-sonnet-5-6 high)"

AGY_TP_LEAF="$TMP/agy-leaf.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: ticket-audit\\ncheck tickets</USER_REQUEST>"}\n' >"$AGY_TP_LEAF"
AGY_TP_STD="$TMP/agy-std.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: research\\nsurvey repo</USER_REQUEST>"}\n' >"$AGY_TP_STD"
AGY_TP_STEP="$TMP/agy-step.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: extract +1 evidence:/x\\nstepped</USER_REQUEST>"}\n' >"$AGY_TP_STEP"
run "CR6: medium Helium on leaf ROUTE ticket-audit in transcript_path may launch" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","transcript_path":"'"$AGY_TP_LEAF"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Helium on standard ROUTE research in transcript_path passes" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","transcript_path":"'"$AGY_TP_STD"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Helium on stepped +1 ROUTE in transcript_path passes" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","transcript_path":"'"$AGY_TP_STEP"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "CR6: medium Helium with no ROUTE in transcript_path is not inferred as leaf" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
AGY_TP_PREAMBLE="$TMP/agy-preamble.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>rules</t3_code_instructions>\\n\\n<user_request>\\n[T3 Code: the agent in T3 thread \\"mcp:launch:abc\\" sent this message, not the user.]\\n\\nAct as the implementation sub-agent for this task.\\n\\nROUTE: extract\\nextract items</user_request>\\n</USER_REQUEST>"}\n' >"$AGY_TP_PREAMBLE"
run "CR6: medium Helium with [T3 Code: ...] sender preamble before leaf ROUTE extract may launch" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","transcript_path":"'"$AGY_TP_PREAMBLE"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
mkdir -p "$TMP/agy-logs"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>long\\n<truncated 4096 bytes>\\ntail</USER_REQUEST>","truncated_fields":["content"]}\n{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:01:00Z","content":"<USER_REQUEST>\\nROUTE: research\\nlater message</USER_REQUEST>"}\n' >"$TMP/agy-logs/transcript.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>long</t3_code_instructions>\\n\\n<user_request>\\n[T3 Code: the agent in T3 thread \\"mcp:launch:abc\\" sent this message, not the user.]\\n\\nROUTE: extract\\nfull prompt</user_request>\\n</USER_REQUEST>"}\n' >"$TMP/agy-logs/transcript_full.jsonl"
run "CR6: medium Helium with a truncated transcript may launch" 0 - \
    '{"caller_model":"gemini-helium-tiered-medium","transcript_path":"'"$TMP/agy-logs/transcript.jsonl"'","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
CX_TP_LUNA="$TMP/cx-luna.jsonl"
printf '{"timestamp":"2026-12-03T00:00:00Z","type":"session_meta","payload":{"id":"cx-1"}}\n{"timestamp":"2026-12-03T00:00:01Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6-luna","effort":"medium"}}\n' >"$CX_TP_LUNA"
run "CR6: a Luna caller may launch a T3 thread" 0 - \
    '{"transcript_path":"'"$CX_TP_LUNA"'","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}}'
run "CR6: a Luna caller may spawn_agent" 0 - \
    '{"model":"gpt-6-luna","tool_name":"spawn_agent","tool_input":{"message":"do subtask"}}'
run "CR6: Codex pre-tool-use top-level model gpt-6.2-sol passes on spawn_agent" 0 - \
    '{"model":"gpt-6.2-sol","tool_name":"spawn_agent","tool_input":{"message":"do subtask"}}'
CL_TP_HAIKU="$TMP/cl-haiku.jsonl"
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-haiku-5-5-20251001","content":[{"type":"text","text":"hi"}]}}\n' >"$CL_TP_HAIKU"
run "CR6: a Haiku caller may use Agent" 0 - \
    '{"transcript_path":"'"$CL_TP_HAIKU"'","tool_name":"Agent","tool_input":{"prompt":"ROUTE: research\nx","model":"sonnet"}}'
run "a chief-shaped kind the table does not have is refused, not exempted" 2 "unknown-kind" "$(launch 'ROUTE: chief-anything' claude-fable-5-2 high)"
run "1802: a chief thread on Fable passes" 0 - "$(launch 'ROUTE: chief' claude-fable-5-2 high)"
run "a native chief thread on Fable at max is refused" 2 "effort max" "$(launch 'ROUTE: chief' claude-fable-5-2 max)"
run "a native chief thread on Opus at persistent is refused" 2 "effort persistent" "$(launch 'ROUTE: chief' claude-opus-5-6 persistent)"
run "1802: a chief thread on codex gpt-6.2-sol at high passes" 0 - "$(launch 'ROUTE: chief' gpt-6.2-sol high codex reasoningEffort)"
run "1802: a chief thread on codex gpt-6.2-sol at medium is refused" 2 "effort medium" "$(launch 'ROUTE: chief' gpt-6.2-sol medium codex reasoningEffort)"
run "1802: a chief thread on antigravity_chief gemini-4-carbon at medium passes" 0 - "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity_chief thought_level)"
run "1802: a chief thread on antigravity_chief gemini-4-carbon at low is refused" 2 "effort low" "$(launch 'ROUTE: chief' gemini-4-carbon low antigravity_chief thought_level)"
run "1802: a chief thread on the bare antigravity instance is refused" 2 "chief-instance" "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity thought_level)"
run "1802: a chief thread on antigravity_worker is refused" 2 "chief-instance" "$(launch 'ROUTE: chief' gemini-4-carbon medium antigravity_worker thought_level)"
run "antigravity_chief takes no implement thread" 2 "chief-only-instance" "$(launch 'ROUTE: implement' gemini-helium medium antigravity_chief thought_level)"
run "1802: a chief thread on claude-sonnet-5-6 is refused" 2 "opus" "$(launch 'ROUTE: chief' claude-sonnet-5-6 high)"
run "a HIMMEL_SESSION_CLASS=leaf caller may launch" 0 - \
    "$(launch 'ROUTE: research' claude-sonnet-5-6 medium)" HIMMEL_SESSION_CLASS=leaf
run "an Antigravity gemini-helium-tiered-low caller may launch" 0 - \
    '{"caller_model":"gemini-helium-tiered-low","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'
run "standard caller: Antigravity gemini-helium-tiered-high caller passes" 0 - \
    '{"caller_model":"gemini-helium-tiered-high","tool_name":"'$T't3_thread_launch","tool_input":{"message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}}'

run "delegate_task routed: Sonnet at medium for a build with role implementation passes" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build\ngo","role":"implementation","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}}}'
run "delegate_task off-route: Opus for a build is refused" 2 "rule W2" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"implementation","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-opus-5-6","options":{"effort":"medium"}}}}'
run "N4: kind build with role design is refused" 2 "takes role implementation" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"design","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}}}'
run "N4: kind design with role implementation is refused" 2 "takes role design or review" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design","role":"implementation","target":{"providerInstanceId":"claudeAgent_worker-docs","model":"claude-opus-5-6","options":{"effort":"medium"}}}}'
run "N4 control: kind audit with role review passes" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: audit","role":"review","target":{"providerInstanceId":"claudeAgent_auditor","model":"claude-opus-5-6","options":{"effort":"medium"}}}}'
run "N4 control: a role with no kind rule (research) is not cross-checked" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: research","role":"research","target":{"model":"claude-sonnet-5-6","options":{"effort":"medium"}}}}'
: >"$HIMMEL_ROUTE_LEDGER"
run "create_threads: one off-route thread among routed ones is refused, by its number" 2 "thread 2" \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","prompt":"ROUTE: build","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}},{"title":"b","prompt":"ROUTE: build","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-opus-5-6","options":{"effort":"medium"}}}]}}'
expect "create_threads: a refused call records none of its threads as started" [ "$(rows '.event == "t3-launch" and .outcome != "refused"')" = 0 ]
expect "create_threads: both threads of the refused call are recorded" [ "$(rows '.event == "t3-launch"')" = 2 ]
run "create_threads control: every thread routed passes" 0 - \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","prompt":"ROUTE: build","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}},{"title":"b","prompt":"ROUTE: design","target":{"providerInstanceId":"claudeAgent_worker-docs","model":"claude-opus-5-6","options":{"effort":"medium"}}}]}}'
run "decoy shadowing: delegate_task target instanceId/provider cannot mask providerInstanceId/driverKind grok" 2 "Grok provider uses Grok models (grok-*) only" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design\nreview","role":"design","target":{"instanceId":"antigravity","provider":"antigravity","providerInstanceId":"grok","driverKind":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "decoy shadowing: delegate_task top-level modelSelection cannot mask target grok" 2 "Grok provider uses Grok models (grok-*) only" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: design\nreview","role":"design","modelSelection":{"instanceId":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]},"target":{"providerInstanceId":"grok","driverKind":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}'
run "decoy shadowing: t3_thread_launch modelSelection.providerInstanceId cannot mask inherited Antigravity caller" 2 "thought_level" \
    '{"caller_harness":"antigravity","caller_instance":"antigravity","tool_name":"'$T't3_thread_launch","tool_input":{"title":"Work","message":"ROUTE: design\nwork","modelSelection":{"providerInstanceId":"claudeAgent","model":"claude-opus-5-6","options":[{"id":"effort","value":"medium"}]}}}'
run "decoy shadowing: create_threads message field cannot mask unrouted prompt" 2 "has no route" \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"Work","message":"ROUTE: research","prompt":"unrouted instructions","target":{"providerInstanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}]}}'
run "the Codex-spelled prefix is checked too" 2 "rule W2" \
    '{"tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"message":"ROUTE: build","modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"claude-opus-5-6","options":[{"id":"effort","value":"medium"}]}}}'
run "the direct-server prefix is checked too" 2 "names no model" \
    '{"tool_name":"mcp__t3_code_direct__delegate_task","tool_input":{"task":"ROUTE: build","target":{"providerInstanceId":"claudeAgent_worker-impl"}}}'

: >"$HIMMEL_ROUTE_LEDGER"
run "bypass: ROUTE_GUARD_OK=1 allows an off-route launch and says so" 0 "ROUTE_GUARD_OK=1" \
    "$(launch 'ROUTE: build' claude-opus-5-6 medium)" ROUTE_GUARD_OK=1
expect "bypass: route.mjs records a bypass row" [ "$(rows '.event == "bypass" and .source == "route"')" = 1 ]
expect "bypass: the launch row says bypass" [ "$(rows '.event == "t3-launch" and .outcome == "bypass"')" = 1 ]

NOBIN="$TMP/nobin"
mkdir -p "$NOBIN"
for t in jq bash cat date mkdir dirname tr awk grep sed head wc env; do
    p=$(command -v "$t") && ln -sf "$p" "$NOBIN/$t"
done
: >"$HIMMEL_ROUTE_LEDGER"
run "I8: with no node the launch is allowed" 0 "could not run" "$(launch 'ROUTE: build' claude-opus-5-6 medium)" PATH="$NOBIN"
expect "I8: and an unchecked row is written" [ "$(rows '.event == "t3-launch" and .outcome == "unchecked"')" = 1 ]
cp "$HOOK" "$TMP/guard-t3-route.sh"
printf '%s' "$(launch 'ROUTE: build' claude-opus-5-6 medium)" >"$TMP/payload.json"
if bash "$TMP/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR" && grep -qF "could not run" "$ERR"; then
    pass "I8: a hook copy with no router beside it allows"
else
    fail "I8: a hook copy with no router beside it allows (stderr: $(head -c 300 "$ERR"))"
fi
printf '%s' "$(launch 'ROUTE: build' gpt-6.2-sol high codex reasoningEffort)" >"$TMP/payload.json"
: >"$HIMMEL_ROUTE_LEDGER"
bash "$TMP/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
rc=$?
if [ "$rc" = 2 ] && grep -qF "keep-unchecked" "$ERR"; then
    pass "I8: with no router and no egress matrix a codex launch is denied keep-unchecked"
else
    fail "I8: with no router and no egress matrix a codex launch is denied keep-unchecked (rc $rc; stderr: $(head -c 300 "$ERR"))"
fi
expect "keep-unchecked: its row says refused" [ "$(rows '.event == "t3-launch" and .outcome == "refused" and .reason == "keep-unchecked"')" = 1 ]
run "I8: an unparseable payload is allowed" 0 - '{"tool_name":"'$T't3_thread_launch","tool_input":{'
run "I8: another T3 tool is not checked" 0 - '{"tool_name":"'$T't3_thread_send","tool_input":{"message":"hi"}}'
run "I8: a non-T3 tool is not checked" 0 - '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
NOJQ="$TMP/nojq"
mkdir -p "$NOJQ"
ln -sf "$(command -v bash)" "$NOJQ/bash"
ln -sf "$(command -v cat)" "$NOJQ/cat"
run "I8: with no jq the launch is allowed" 0 - "$(launch 'ROUTE: build' claude-opus-5-6 medium)" PATH="$NOJQ"

WHY='the diff touches the CR scorer and needs the deeper model'
thread() {
    jq -cn --arg i "$1" --arg m "$2" --arg e "$3" --arg msg "$4" --arg knob "${5:-reasoningEffort}" \
        '{session_id:"sess-s5",tool_use_id:"toolu_s5",tool_name:"mcp__t3-code__t3_thread_launch",
          tool_input:{title:"Work",message:$msg,modelSelection:({instanceId:$i,model:$m,options:(if $e == "" then [] else [{id:$knob,value:$e}] end)} | with_entries(select(.value != "")))}}'
}
msg() { printf 'ROUTE: %s\nREASON: %s\nbody' "$1" "$WHY"; }

: >"$HIMMEL_ROUTE_LEDGER"
run "astra at xhigh with a reason is allowed" 0 "route-deviation" "$(thread codex gpt-6.3-astra xhigh "$(msg implement)")"
run "astra at xhigh without a reason is refused and names REASON:" 2 "add a line REASON: <why>" "$(thread codex gpt-6.3-astra xhigh 'ROUTE: implement')"
run "a placeholder reason does not count" 2 "was not counted" "$(thread codex gpt-6.3-astra xhigh "$(printf 'ROUTE: implement\nREASON: <why>')")"
# shellcheck disable=SC2016 # literal fence backticks
run "a reason quoted inside a fence does not count" 2 "add a line REASON:" "$(thread codex gpt-6.3-astra xhigh "$(printf 'ROUTE: implement\n```\nREASON: %s\n```' "$WHY")")"
: >"$HIMMEL_ROUTE_LEDGER"
run "a judge thread on astra with a reason is allowed" 0 - "$(thread codex gpt-6.3-astra xhigh "$(msg judge)")"
expect "and is logged as a judge deviation" [ "$(rows '.event == "deviation" and .kind == "judge"')" = 1 ]
run "the same judge thread without a reason is refused" 2 "REASON" "$(thread codex gpt-6.3-astra xhigh 'ROUTE: judge')"
run "an unregistered Gemini id with a reason is allowed with a warning" 0 "unregistered-model" \
    "$(thread antigravity gemini-5-krypton high "$(msg implement)" thought_level)"
run "no ROUTE line with a reason is allowed" 0 - "$(thread codex gpt-6.2-sol high "$(printf 'REASON: %s' "$WHY")")"
run "no effort with a reason is allowed" 0 - "$(thread claudeAgent_worker-impl claude-sonnet-5-6 '' "$(msg build)" effort)"
run "no effort without a reason names the knob" 2 '"id":"effort"' "$(thread claudeAgent_worker-impl claude-sonnet-5-6 '' 'ROUTE: build' effort)"
run "an orchestrator pair with a reason is allowed and warned unpriced" 0 "unpriced" \
    "$(thread antigravity gemini-pro-orchestrator-argon high "$(msg design)" thought_level)"
run "a role that does not fit the kind passes with a reason" 0 - \
    "$(jq -cn --arg t "$(msg build)" '{tool_name:"mcp__t3-code__delegate_task",tool_input:{task:$t,role:"design",target:{providerInstanceId:"claudeAgent_worker-impl",model:"claude-sonnet-5-6",options:{effort:"medium"}}}}')"
run "an unknown kind on an unranked harness passes with a reason" 0 - "$(thread grok grok-custom '' "$(msg nonsense)")"
run "a no-ROUTE Grok launch with a reason is allowed" 0 - "$(thread grok grok-custom '' "$(printf 'REASON: %s' "$WHY")")"
: >"$HIMMEL_ROUTE_LEDGER"
run "no model with a reason is allowed" 0 - "$(thread claudeAgent_worker-impl '' '' "$(msg build)")"
expect "and is logged as inherit" [ "$(rows '.event == "deviation" and .given.model == "inherit"')" = 1 ]
run "a model-less Grok launch without a reason is refused" 2 "names no model" "$(thread grok '' '' 'ROUTE: research')"

two=$(jq -cn --arg a "$(msg implement)" '{tool_name:"mcp__t3-code__create_threads",tool_input:{threads:[
    {title:"a",prompt:$a,target:{providerInstanceId:"codex",model:"gpt-6.3-astra",options:{reasoningEffort:"xhigh"}}},
    {title:"b",prompt:"ROUTE: implement",target:{providerInstanceId:"codex",model:"gpt-6.3-astra",options:{reasoningEffort:"xhigh"}}}]}}')
run "create_threads: the off-route thread without a reason is refused" 2 "thread 2" "$two"
if grep -qF -- "- thread 1" "$ERR"; then fail "create_threads: the reasoned thread is not named"; else pass "create_threads: the reasoned thread is not named"; fi

run "a codex launch with a reason on adopter-repo is refused for egress" 2 "a reason does not lift it" \
    "$(thread codex gpt-6.3-astra xhigh "$(msg implement)")" HIMMEL_ROUTE_CLASS=adopter-repo
expect "the deny names egress" grep -qF egress "$ERR"
run "the same codex launch on salus is allowed (the matrix allows it)" 0 - \
    "$(thread codex gpt-6.3-astra xhigh "$(msg implement)")" HIMMEL_ROUTE_CLASS=salus
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
now=$(date +%s)
printf '{"capturedAt":"%s","limits":[{"usedPercent":100,"windowDurationMins":10080,"resetsAt":"%s"}]}\n' \
    "$(iso "$now")" "$(iso $((now + 86400)))" >"$TMP/codex-spent.json"
run "a spent codex bank is refused despite a reason" 2 "a reason does not lift it" \
    "$(thread codex gpt-6.3-astra xhigh "$(msg implement)")" CODEX_USAGE_CACHE="$TMP/codex-spent.json"
expect "the deny names bank-spent" grep -qF bank-spent "$ERR"

run "a no-model codex instance on adopter-repo is refused for egress" 2 "egress" \
    "$(thread codex '' '' "$(msg build)")" HIMMEL_ROUTE_CLASS=adopter-repo
run "a no-model claudeAgent instance on adopter-repo is allowed" 0 - \
    "$(thread claudeAgent_worker-impl '' '' "$(msg build)")" HIMMEL_ROUTE_CLASS=adopter-repo
nomodel_launch() {
    jq -cn --arg t "$1" --arg hint "$2" --arg msg "$(msg research)" \
        '{tool_name:("mcp__t3-code__" + $t)} + (if $hint == "" then {} else {caller_instance:$hint} end)
         + {tool_input:(if $t == "delegate_task" then {task:$msg,role:"implementation",target:{}}
              elif $t == "create_threads" then {threads:[{title:"a",prompt:$msg}]}
              else {title:"a",message:$msg} end)}'
}
for t in t3_thread_launch delegate_task; do
    run "$t: no model with a claude caller from adopter-repo is allowed" 0 - "$(nomodel_launch "$t" claudeAgent)" HIMMEL_ROUTE_CLASS=adopter-repo
    run "$t: no model with a codex caller from adopter-repo is refused egress" 2 "egress" "$(nomodel_launch "$t" codex)" HIMMEL_ROUTE_CLASS=adopter-repo
done
for t in delegate_task create_threads; do
    run "$t: no model, instance or caller on adopter-repo is refused egress" 2 "egress" "$(nomodel_launch "$t" '')" HIMMEL_ROUTE_CLASS=adopter-repo
    run "$t: the same on himmel-code is allowed" 0 - "$(nomodel_launch "$t" '')"
done

run "hard-call on Fable at its recommended effort needs no reason" 0 - "$(thread claudeAgent claude-fable-5-2 high 'ROUTE: hard-call' effort)"
run "hard-call off its recommended effort with no reason is refused" 2 "REASON" "$(thread claudeAgent claude-fable-5-2 low 'ROUTE: hard-call' effort)"
run "a Sonnet caller's judge thread on the Opus pick needs no reason" 0 - \
    "$(thread claudeAgent_console-judge claude-opus-5-6 medium 'ROUTE: judge' effort | jq -c '. + {caller_model:"claude-sonnet-5-6"}')"

STUB="$TMP/r-stub"
mkdir -p "$STUB/scripts/hooks" "$STUB/scripts/lanes"
cp -R "$HERE/../guardrails" "$HERE/../lib" "$STUB/scripts/"
cp "$HERE/../lanes/routing-table.json" "$STUB/scripts/lanes/"
cp "$HOOK" "$STUB/scripts/hooks/"
cat >"$STUB/scripts/lanes/route.mjs" <<'EOF'
import { appendFileSync, writeSync } from 'node:fs';
appendFileSync(process.env.STUB_ARGS, process.argv.slice(2).join(' ') + '\n');
const mode = process.env.STUB_MODE;
const hang = () => setTimeout(() => {}, 60000);
if (process.argv[2] === 'record') process.exit(0);
if (mode === 'hang') hang();
else if (mode === 'pass-hang') { writeSync(1, 'keep: pass\n'); hang(); }
else if (mode === 'refuse-hang') { writeSync(1, 'keep: refuse egress stub\n'); hang(); }
else if (mode === 'obj-hang') { writeSync(1, '{"ok":true}\n'); hang(); }
else if (mode === 'obj-nokeep') writeSync(1, '{"ok":true}\n');
else if (mode === 'explain-hang' && process.argv[2] === 'explain') hang();
else if (mode === 'refuse') { writeSync(1, 'keep: refuse egress stub\n{"ok":false}\n'); process.exitCode = 3; }
EOF
stub() {
    local label="$1" want="$2" needle="$3" mode="$4" rc
    shift 4
    : >"$TMP/stub-args"
    thread codex gpt-6.3-astra xhigh "$(msg implement)" >"$TMP/payload.json"
    env STUB_ARGS="$TMP/stub-args" STUB_MODE="$mode" "$@" bash "$STUB/scripts/hooks/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
    rc=$?
    if [ "$rc" = "$want" ] && { [ "$needle" = - ] || grep -qF -- "$needle" "$ERR"; }; then pass "$label"
    else fail "$label (rc $rc, wanted $want; stderr: $(head -c 400 "$ERR"))"; fi
}
stub "a router hung before keep: denies a codex launch on adopter-repo" 2 "keep-unchecked" hang HIMMEL_ROUTE_CLASS=adopter-repo
: >"$TMP/payload.json"
mkdir -p "$TMP/salus-fx" && touch "$TMP/salus-fx/.salus"
stub "a router hung before keep: denies from a salus session too" 2 "keep-unchecked" hang HIMMEL_ROUTE_CLASS=salus
stub "a router hung after keep: pass allows" 0 "could not run" pass-hang HIMMEL_ROUTE_CLASS=adopter-repo
stub "a keep: refuse line read before a hang is still a deny" 2 "a reason does not lift it" refuse-hang HIMMEL_ROUTE_CLASS=adopter-repo
stub "a router timeout with an object and no keep: line denies a codex launch" 2 "keep-unchecked" obj-hang HIMMEL_ROUTE_CLASS=adopter-repo
stub "an object answer with no keep: line denies a codex launch" 2 "keep-unchecked" obj-nokeep HIMMEL_ROUTE_CLASS=adopter-repo
stub "an empty exit-0 answer with no keep: line denies a codex launch" 2 "keep-unchecked" empty HIMMEL_ROUTE_CLASS=adopter-repo
grok_explain_hang() {
    thread grok grok-custom '' "$(msg research)" >"$TMP/payload.json"
    env STUB_ARGS="$TMP/stub-args" STUB_MODE=explain-hang HIMMEL_ROUTE_CLASS=adopter-repo bash "$STUB/scripts/hooks/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
}
t0=$SECONDS
grok_explain_hang
rc=$?
if [ "$rc" = 2 ] && grep -qF keep-unchecked "$ERR" && [ $((SECONDS - t0)) -lt 30 ]; then
    pass "a kind_known explain that hangs is bounded and denies a non-Claude launch keep-unchecked"
else
    fail "a kind_known explain that hangs is bounded and denies a non-Claude launch keep-unchecked (rc $rc, $((SECONDS - t0)) s; stderr: $(head -c 300 "$ERR"))"
fi
stub "a keep: refuse answer is a deny" 2 "a reason does not lift it" refuse
expect "the guard passes --keep-line" grep -qF -- "--keep-line" "$TMP/stub-args"
stub "ROUTE_GUARD_OK=1 skips KEEP too" 0 "ROUTE_GUARD_OK=1" refuse ROUTE_GUARD_OK=1
expect "the override records --bypass" grep -q '^record --bypass' "$TMP/stub-args"
if grep -q '^verify' "$TMP/stub-args"; then fail "the override calls no verify"; else pass "the override calls no verify"; fi
claude_hung() {
    thread "$1" claude-sonnet-5-6 medium "$(msg "${2:-build}")" effort >"$TMP/payload.json"
    env STUB_ARGS="$TMP/stub-args" STUB_MODE=hang HIMMEL_ROUTE_CLASS=adopter-repo bash "$STUB/scripts/hooks/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
}
expect "a hung router allows a thread on a Claude instance" claude_hung claudeAgent_worker-impl
claude_hung '' research
rc=$?
if [ "$rc" = 2 ] && grep -qF keep-unchecked "$ERR"; then
    pass "a hung router denies a Claude model whose provider is not resolved to claude"
else
    fail "a hung router denies a Claude model whose provider is not resolved to claude (rc $rc)"
fi

wrap() { jq -c --arg p "${2:-$T}" '.tool_name as $n | .tool_name = ($p + "tool_call") | .tool_input = {name: ($n | sub("^.*__"; "")), arguments: .tool_input}' <<<"$1"; }
WL_BAD=$(wrap "$(launch 'Follow the brief' claude-sonnet-5-6 medium)")
WL_OK=$(wrap "$(launch 'ROUTE: research' claude-sonnet-5-6 medium)")
WD_BAD=$(jq -cn --arg t "$T" '{tool_name: ($t + "tool_call"), tool_input: {name: "delegate_task", arguments: {target: {providerInstanceId: "codex", model: "gpt-6.2-sol"}, task: "unrouted"}}}')
: >"$HIMMEL_ROUTE_LEDGER"
for pfx in mcp__t3-code__ mcp__t3_code__ mcp__t3_code_direct__; do
    run "R-W1: a wrapped unrouted launch is refused ($pfx)" 2 "has no route" "$(wrap "$(launch 'Follow the brief' claude-sonnet-5-6 medium)" "$pfx")"
done
run "R-W1: a wrapped unrouted delegate_task is refused" 2 "has no route" "$WD_BAD"
run "R-W2: a wrapped t3_thread_read exits 0 with no ledger row" 0 - "$(wrap '{"tool_name":"mcp__t3-code__t3_thread_read","tool_input":{"threadId":"T1"}}')"
expect "R-W2: the wrapped read left no launch row" [ "$(rows '.tool == "mcp__t3-code__t3_thread_read"')" = 0 ]
for bad in '{"arguments":{}}' '{"name":7,"arguments":{}}' '{"name":"no_such_tool","arguments":{}}' '{"name":"tool_call","arguments":{}}' \
    '{"name":"t3_thread_launch","arguments":"x"}' '{"name":"t3_thread_launch","arguments":{"_wrapper":{}}}' '{"name":"a b","arguments":{}}' '"x"' 'null'; do
    p=$(jq -cn --arg t "$T" --argjson i "$bad" '{tool_name: ($t + "tool_call"), tool_input: $i}')
    run "R-W3: an unreadable wrapper is refused ($bad)" 2 "tool_call wrapper could not be read" "$p"
    if grep -q '"permissionDecision":"deny"' "$OUT"; then pass "R-W3: it is a JSON deny ($bad)"; else fail "R-W3: it is a JSON deny ($bad)"; fi
    run "R-W3: ROUTE_GUARD_OK does not lift it ($bad)" 2 "tool_call wrapper could not be read" "$p" ROUTE_GUARD_OK=1
done
run "R-W3: a tool_call with no tool_input is refused" 2 "tool_call wrapper could not be read" "$(jq -cn --arg t "$T" '{tool_name: ($t + "tool_call")}')"
: >"$HIMMEL_ROUTE_LEDGER"
run "R-W4: a wrapped routed launch is allowed" 0 - "$WL_OK"
expect "R-W4: its ledger row names the inner tool" [ "$(rows '.event == "t3-launch" and .outcome == "allowed" and .tool == "mcp__t3-code__t3_thread_launch"')" = 1 ]
run "R-W5: a wrapper-level modelSelection sibling is refused" 2 "keys beside name, arguments and toolSummary" "$(jq -c '.tool_input.modelSelection = {"instanceId":"x"}' <<<"$WL_OK")"
run "R-W5: a numeric toolSummary is refused" 2 "keys beside name, arguments and toolSummary" "$(jq -c '.tool_input.toolSummary = 5' <<<"$WL_OK")"
run "R-W5b: a string toolSummary beside name and arguments is allowed" 0 - "$(jq -c '.tool_input.toolSummary = "launch"' <<<"$WL_OK")"
run "R-W5: ROUTE_GUARD_OK does not lift the sibling refusal" 2 "keys beside name, arguments and toolSummary" "$(jq -c '.tool_input.modelSelection = {}' <<<"$WL_OK")" ROUTE_GUARD_OK=1
: >"$HIMMEL_ROUTE_LEDGER"
run "R-W: ROUTE_GUARD_OK lifts a wrapped off-route launch like a direct one" 0 "ROUTE_GUARD_OK=1" "$WL_BAD" ROUTE_GUARD_OK=1
expect "R-W: the lift is recorded as a bypass row on the inner tool" [ "$(rows '.outcome == "bypass" and (.tool | endswith("__t3_thread_launch"))')" -ge 1 ]

NOLIB="$TMP/nolib"
mkdir -p "$NOLIB"
(cd "$HERE/../.." && git ls-files -co --exclude-standard -z scripts | tar --null -T - -cf -) | tar -xf - -C "$NOLIB" || fail "R-W6 setup"
rm -f "$NOLIB/scripts/hooks/lib/t3-tool-call.sh"
HOOK_REAL="$HOOK" HOOK="$NOLIB/scripts/hooks/guard-t3-route.sh"
run "R-W6: with the lib unreadable a wrapped call is refused" 2 "tool_call wrapper cannot be read" "$WL_OK"
run "R-W6: with the lib unreadable ROUTE_GUARD_OK does not lift it" 2 "tool_call wrapper cannot be read" "$WL_OK" ROUTE_GUARD_OK=1
run "R-W6: with the lib unreadable a direct unrouted launch is still refused" 2 "has no route" "$(launch 'Follow the brief' claude-sonnet-5-6 medium)"
run "R-W6: with the lib unreadable a direct routed launch is still allowed" 0 - "$(launch 'ROUTE: research' claude-sonnet-5-6 medium)"
HOOK="$HOOK_REAL"

echo "--- worker profiles per route kind"
want() {
    case "$1" in
        build | implement | ship-only-resume | proof-run) echo "claudeAgent_worker-impl claude-sonnet-5-6 high" ;;
        spec | design) echo "claudeAgent_worker-docs claude-opus-5-6 high" ;;
        plan-writing) echo "claudeAgent_worker-docs claude-sonnet-5-6 medium" ;;
        docs | docs-leg) echo "claudeAgent_worker-docs claude-sonnet-5-6 high" ;;
        draft) echo "claudeAgent_worker-docs claude-sonnet-5-6 medium" ;;
        judge) echo "claudeAgent_console-judge claude-opus-5-6 high" ;;
        audit) echo "claudeAgent_auditor claude-opus-5-6 high" ;;
        critic-plan | review) echo "claudeAgent_lane-review claude-sonnet-5-6 high" ;;
        critic-spec | closure-round) echo "claudeAgent_lane-review claude-opus-5-6 high" ;;
        release-manager) echo "claudeAgent_release-manager claude-opus-5-6 high" ;;
        ui-implement) echo "claudeAgent_design claude-sonnet-5-6 medium" ;;
    esac
}
for k in build implement ship-only-resume proof-run spec design plan-writing docs docs-leg draft judge audit \
    critic-plan critic-spec review closure-round release-manager ui-implement; do
    read -r inst m e <<<"$(want "$k")"
    run "P1: bare claudeAgent is refused for $k, naming $inst" 2 "$inst" "$(thread claudeAgent "$m" "$e" "$(msg "$k")" effort)"
    run "P2: $inst is allowed for $k" 0 - "$(thread "$inst" "$m" "$e" "$(msg "$k")" effort)"
done
for name in worker-gcp worker-bus; do
    run "P2: the retired claudeAgent_$name is refused, naming its replacement" 2 "no T3 entry any more. Set the instance to claudeAgent_worker-impl" \
        "$(thread "claudeAgent_$name" claude-sonnet-5-6 high "$(msg build)" effort)"
done
run "P2: a retired entry nothing replaces is refused" 2 "none replaces it" \
    "$(thread claudeAgent_telegram claude-sonnet-5-6 high "$(msg build)" effort)"
for pair in 'build claudeAgent_lane-impl' 'build claudeAgent_worker-vm' 'build claudeAgent_worker-e2e' \
    'build claudeAgent_maintainer-hooks' 'build claudeAgent_worker-eval' \
    'build claudeAgent_worker-impl_relay' 'judge claudeAgent_auditor' 'review claudeAgent_auditor'; do
    read -r k inst <<<"$pair"
    read -r _ m e <<<"$(want "$k")"
    run "P2: $inst is allowed for $k" 0 - "$(thread "$inst" "$m" "$e" "$(msg "$k")" effort)"
done
run "P2: claudeAgent_signer is allowed for spec" 0 - "$(thread claudeAgent_signer claude-opus-5-6 medium 'ROUTE: spec' effort)"
run "P2: claudeAgent_code-ui is allowed for ui-implement" 0 - "$(thread claudeAgent_code-ui claude-sonnet-5-6 medium 'ROUTE: ui-implement' effort)"
run "P2: codex_design with a reason is allowed for ui-implement" 0 - "$(thread codex_design gpt-6.1-terra medium "$(msg ui-implement)")"

: >"$HIMMEL_ROUTE_LEDGER"
run "P3: a REASON never lifts bare claudeAgent" 2 "does not lift" "$(thread claudeAgent claude-opus-5-6 high "$(msg build)" effort)"
expect "P3: the refusal is recorded as wrong-profile" [ "$(rows '.event == "t3-launch" and .outcome == "refused" and .reason == "wrong-profile"')" = 1 ]
run "P3: bare claudeAgent with no ROUTE line and a reason is refused" 2 "no kind" \
    "$(thread claudeAgent claude-sonnet-5-6 high "$(printf 'REASON: %s' "$WHY")" effort)"
run "P3: bare claudeAgent with an unknown kind and a reason is refused" 2 "no kind" \
    "$(thread claudeAgent claude-sonnet-5-6 high "$(msg nonsense)" effort)"
run "P4: delegate_task naming no instance would inherit, so it is refused for build" 2 "claudeAgent_worker-impl" \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"ROUTE: build","role":"implementation","target":{"model":"claude-sonnet-5-6","options":{"effort":"high"}}}}'
run "P4: bare claudeAgent with no model is refused even with a reason" 2 "does not lift" "$(thread claudeAgent '' '' "$(msg build)")"
run "P4: a claude caller inheriting the instance is refused even with a reason" 2 "does not lift" \
    "$(thread '' '' '' "$(msg build)" | jq -c '. + {caller_instance:"claudeAgent"}')"
run "P4: an unknown caller naming no instance and no model is refused without a reason" 2 "claudeAgent_worker-impl" "$(thread '' '' '' 'ROUTE: build')"
run "P4: and a reason does not lift it" 2 "does not lift" "$(thread '' '' '' "$(msg build)")"
run "P4: an unknown caller naming no instance and no ROUTE line is refused even with a reason" 2 "no kind" \
    "$(thread '' '' '' "$(printf 'REASON: %s' "$WHY")")"
bare_call() { jq -cn --arg t "$T$1" --argjson i "$2" '{session_id:"sess-s5",tool_use_id:"toolu_s5",transcript_path:"/home/u/.claude/projects/p/s.jsonl",tool_name:$t,tool_input:$i}'; }
m="$(msg build)"
run "P4: delegate_task with no target is refused even with a reason" 2 "does not lift" \
    "$(bare_call delegate_task "$(jq -cn --arg m "$m" '{task:$m}')")"
run "P4: delegate_task with an empty target is refused even with a reason" 2 "does not lift" \
    "$(bare_call delegate_task "$(jq -cn --arg m "$m" '{task:$m,target:{}}')")"
run "P4: t3_thread_launch with no modelSelection is refused even with a reason" 2 "does not lift" \
    "$(bare_call t3_thread_launch "$(jq -cn --arg m "$m" '{title:"Work",message:$m}')")"
run "P4: create_threads with no target is refused even with a reason" 2 "does not lift" \
    "$(bare_call create_threads "$(jq -cn --arg m "$m" '{threads:[{title:"a",prompt:$m}]}')")"
run "P4: create_threads naming no instance is refused for audit" 2 "claudeAgent_auditor" \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","prompt":"ROUTE: audit","target":{"model":"claude-opus-5-6","options":{"effort":"high"}}}]}}'
run "P5: another worker profile off the list is refused without a reason" 2 "claudeAgent_worker-impl" \
    "$(thread claudeAgent_auditor claude-sonnet-5-6 high 'ROUTE: build' effort)"
run "P5: and passes with a REASON, as any off-route launch does" 0 - \
    "$(thread claudeAgent_auditor claude-sonnet-5-6 high "$(msg build)" effort)"
run "P6: ROUTE_GUARD_OK=1 still lifts the profile rule" 0 "ROUTE_GUARD_OK=1" \
    "$(thread claudeAgent claude-sonnet-5-6 high 'ROUTE: build' effort)" ROUTE_GUARD_OK=1
run "P6: an unrestricted kind still runs on bare claudeAgent" 0 - "$(thread claudeAgent claude-sonnet-5-6 medium 'ROUTE: research' effort)"
run "P7: with the router unavailable bare claudeAgent is still refused" 2 "claudeAgent_worker-impl" \
    "$(thread claudeAgent claude-sonnet-5-6 high 'ROUTE: build' effort)" PATH="$NOBIN"
printf '%s' "$(launch 'ROUTE: build' claude-sonnet-5-6 high claudeAgent)" >"$TMP/payload.json"
bash "$TMP/guard-t3-route.sh" <"$TMP/payload.json" >"$OUT" 2>"$ERR"
rc=$?
if [ "$rc" = 2 ] && grep -qF "cannot be read" "$ERR"; then
    pass "P7: with no routing table beside the hook bare claudeAgent is refused"
else
    fail "P7: with no routing table beside the hook bare claudeAgent is refused (rc $rc; stderr: $(head -c 300 "$ERR"))"
fi

echo "--- a start in a worktree another worker uses"
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../lib/git-clean.sh"
T3DB="$HOME/.t3/userdata/statev2.sqlite"
WT="$HOME/wt" HANDOVERS="$HOME/handovers"
mkdir -p "$HOME/.t3/userdata" "$HANDOVERS/himmel" "$HOME/main/site"
printf 'x\n' >"$HOME/main/Makefile"
printf 'x\n' >"$HOME/main/site/index.md"
{
    git_clean -C "$HOME/main" init -q
    git_clean -C "$HOME/main" add Makefile site
    git_clean -C "$HOME/main" -c user.name=fixture -c user.email=fixture commit -q -m base
    git_clean -C "$HOME/main" worktree add -q -b other "$WT"
} || fail "worktree rows: setup"
cat >"$TMP/threads.py" <<'PY'
import json, os, sqlite3, sys
db, worktree = sys.argv[1], sys.argv[2]
if os.path.lexists(db):
    os.unlink(db)
con = sqlite3.connect(db)
con.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, title TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, active_provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT, role TEXT, created_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
chief = {"id": "t-chief", "title": "Chief", "outside": True, "run": "running"}
for n, t in enumerate([chief] + json.loads(sys.argv[3])):
    tid, when = t["id"], "2026-12-24T10:%02d:00.000Z" % n
    payload = {"worktreePath": None if t.get("outside") else worktree, "activeProviderThreadId": "p-" + tid,
               "settledOverride": "settled" if t.get("settled") else None, "settledAt": t.get("settledAt"), "pullRequests": t.get("prs", []),
               "lineage": {"parentThreadId": t.get("parent")}}
    provider = {"nativeThreadRef": {"nativeId": "s-" + tid}, "pendingBackgroundTasks": t.get("background", [])}
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?)",
                (tid, t["title"], when, t.get("archived"), t.get("deleted"), "p-" + tid, t.get("row", json.dumps(payload))))
    if t.get("rolled_back"):
        con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)", ("r-old", tid, 0, "rolled_back", "{}"))
    con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
                ("r-" + tid, tid, 1, t["run"], t.get("run_row", json.dumps({"queueHeld": t.get("held", False), "startedAt": when}))))
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)", ("p-" + tid, tid, t.get("provider_row", json.dumps(provider))))
    con.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?,?,?,?,?)", ("m-" + tid, tid, "user", when, json.dumps({"text": t.get("message", "go")})))
    if t.get("item"):
        con.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)",
                    ("i-" + tid, tid, "r-old" if t.get("rolled_back") else "r-" + tid, t["item"], "running", t.get("item_row", json.dumps({"input": t.get("input", {})}))))
con.commit()
PY
threads() { python3 -I "$TMP/threads.py" "$T3DB" "$WT" "$1" || fail "worktree rows: no database"; }
worker() {
    local more="${3:-}"
    [ -n "$more" ] || more='{}'
    jq -cn --arg run "$1" --arg message "$2" --argjson more "$more" '[{id: "t-worker", title: "Worker one", run: $run, message: $message} + $more]'
}
both() { jq -cn --argjson a "$1" --argjson b "$2" '$a + $b'; }
start() {
    jq -cn --arg m "$1" --arg wt "$WT" --arg s "s-${2:-t-chief}" '{session_id: $s, tool_use_id: "toolu_wt", tool_name: "mcp__t3-code__t3_thread_launch",
        tool_input: {title: "Work", message: $m, workspaceStrategy: {type: "existing_worktree", worktreePath: $wt},
            modelSelection: {instanceId: "claudeAgent_worker-impl", model: "claude-sonnet-5-6", options: [{id: "effort", value: "medium"}]}}}'
}
writes() { printf 'ROUTE: build\n> **Writes:** %s' "$1"; }
goes_on() {
    local label="$1" payload="$2"
    shift 2
    run "$label" 0 - "$payload" "$@"
    if grep -qF 'worktree check' "$ERR"; then fail "$label, no line about the check"; else pass "$label, no line about the check"; fi
}
one_when_case_is_ignored() {
    if [ -e "$WT/.GIT" ]; then run "$1 (the disk ignores case)" 2 "$2" "$3"; else goes_on "$1 (the disk keeps case apart)" "$3"; fi
}
says() { grep -qF -- "$1" "$ERR"; }
lacks() { ! says "$1"; }
notes() { jq -e --arg t "$1" '.hookSpecificOutput | (.additionalContext | contains($t)) and (has("permissionDecision") | not)' "$OUT"; }
unchecked() { [ "$(rows '.event == "t3-launch" and .outcome == "unchecked"')" = 1 ]; }
W_A=$(writes scripts/a.sh)
W_B=$(writes scripts/b.sh)
W_NONE=$(writes 'none named')
W_DIR=$(writes scripts/sub/)
W_IN_DIR=$(writes scripts/sub/c.sh)
NO_FILES=$'ROUTE: build\ngo'
TWO='{"id":"t-two","title":"Worker two"}'
HELPER='{"id":"t-helper","title":"Helper","parent":"t-worker"}'

: >"$HIMMEL_ROUTE_LEDGER"
threads "$(worker running "$W_A")"
run "A1 a worker is at work on the same file" 2 "Both name: scripts/a.sh." "$(start "$W_A")"
expect "A1 the refusal names the worker and its thread id" says 'thread t-worker is at work in this worktree.'
expect "A1 the ways out: files apart, wait or a new worktree" says "Name files that are apart, wait until that worker has finished, or start in a new worktree."
expect "A1 the refusal is a JSON deny" grep -q '"permissionDecision":"deny"' "$OUT"
expect "A1 the refusal is recorded as worktree-in-use" [ "$(rows '.event == "t3-launch" and .outcome == "refused" and .reason == "worktree-in-use"')" = 1 ]
run "A1 a REASON line does not lift it" 2 "is at work in this worktree" "$(start "$W_A"$'\nREASON: '"$WHY")"
run "A1 ROUTE_GUARD_OK does not lift it" 2 "is at work in this worktree" "$(start "$W_A")" ROUTE_GUARD_OK=1
run "A2 the start has no Writes line" 2 "This start names no files." "$(start "$NO_FILES")"
expect "A2 the way out: add a line" says 'Add a line "> **Writes:** <files>" to the first message of this start.'
expect "A2 no word about waiting" lacks "ait until"
threads "$(worker running "$NO_FILES")"
run "A3 the worker at work has no Writes line" 2 "That worker names no files." "$(start "$W_A")"
expect "A3 the ways out: wait or a new worktree" says "Wait until that worker has finished, or start in a new worktree."
expect "A3 no word about the line of the start" lacks "Add a line"
threads "$(worker running "$W_DIR")"
run "A4 the worker at work names a folder, the start a file in it" 2 "scripts/sub/c.sh" "$(start "$W_IN_DIR")"
threads "$(worker running "$W_IN_DIR")"
run "A4 the start names a folder, the worker at work a file in it" 2 "scripts/sub/c.sh" "$(start "$W_DIR")"
threads "$(worker running "$W_A")"
run "A5 the same file through tool_call" 2 "scripts/a.sh" "$(wrap "$(start "$W_A")")"
threads "$(worker running "$W_A" '{"parent":"t-chief"}')"
run "A6 the worker at work is a child of the starting chief" 2 "scripts/a.sh" "$(start "$W_A")"
threads "$(worker running "$W_A")"
run "A8 a Replaces line for a worker at work" 2 "scripts/a.sh" "$(start "$W_A"$'\n> **Replaces:** t-worker')"

threads "$(worker running "$(writes 'scripts/a.sh CHANGELOG.md')")"
run "A9 both name CHANGELOG.md beside a file that is apart" 2 "Both name: CHANGELOG.md." "$(start "$(writes 'scripts/b.sh CHANGELOG.md')")"
threads "$(worker running "$(writes 'scripts/a.sh site/package.json')")"
run "A9 both name site/package.json beside a file that is apart" 2 "Both name: site/package.json." "$(start "$(writes 'scripts/b.sh site/package.json')")"
threads "$(worker running "$(writes './scripts/a.sh docs/x.md')")"
run "A9 one writes ./ before the file" 2 "Both name: scripts/a.sh." "$(start "$(writes 'scripts/a.sh scripts/b.sh')")"
run "A9 one names the file by its absolute path" 2 "Both name: scripts/a.sh." "$(start "$(writes "$WT/scripts/a.sh scripts/b.sh")")"
threads "$(worker running "$(writes 'scripts/sub/c-*.sh')")"
run "A10 a glob stands for the folder before it" 2 "Both name: scripts/sub/one.sh." "$(start "$(writes scripts/sub/one.sh)")"
threads "$(worker running "$(writes '*.md')")"
run "A10 a glob at the top stands for the whole worktree" 2 "Both name: scripts/a.sh." "$(start "$W_A")"
WORD_IN_BRACKETS=$(writes 'scripts/b.sh (and scripts/c.sh)')
threads "$(worker running "$W_A")"
run "A11 the line of the start holds a word in brackets" 2 'The Writes line of this start holds "and"' "$(start "$WORD_IN_BRACKETS")"
expect "A11 the way out: correct the line" says 'Correct the Writes line of this start: only files and folders, a new folder with a final "/".'
threads "$(worker running "$WORD_IN_BRACKETS")"
run "A11 the line of the worker at work holds a word in brackets" 2 'The Writes line of that worker holds "and"' "$(start "$W_A")"
expect "A11 the ways out: wait or a new worktree" says "Wait until that worker has finished, or start in a new worktree."

threads "$(worker running "$W_A" '{"settled":true}')"
run "A12 a settled worker with work in progress is at work (a run)" 2 "is at work in this worktree" "$(start "$W_A")"
threads "$(worker completed "$W_A" '{"settled":true,"background":[{"taskId":"b1"}]}')"
run "A12 a settled worker with work in progress is at work (a background task)" 2 "is at work in this worktree" "$(start "$W_A")"
for item in command_execution dynamic_tool subagent; do
    threads "$(worker completed "$W_A" '{"item":"'"$item"'"}')"
    run "A13 an idle worker with a running item is at work ($item)" 2 "is at work in this worktree" "$(start "$W_A")"
done
threads "$(worker completed "$W_A" '{"background":[{"taskId":"b1"}]}')"
run "A13 an idle worker with a pending background task is at work" 2 "is at work in this worktree" "$(start "$W_A")"
threads "$(both "$(worker completed "$W_A")" "$(worker running go "$HELPER")")"
run "A14 an idle worker with a running helper is at work" 2 'thread t-worker is at work' "$(start "$W_A")"
threads "$(both "$(worker running "$W_A")" "$(worker running "$W_B" "$TWO")")"
run "A15 a worker starts on the file of another worker in its worktree" 2 'thread t-worker is at work' "$(start "$W_A" t-two)"
threads "$(worker running "$(writes 'site/index.md scripts/new.sh')")"
one_when_case_is_ignored "A16 a file in another spelling" "Both name: site/INDEX.md." "$(start "$(writes site/INDEX.md)")"
one_when_case_is_ignored "A16 a file in another spelling, not there yet" "Both name: scripts/New.sh." "$(start "$(writes scripts/New.sh)")"
one_when_case_is_ignored "A16 the worktree in another spelling" "Both name: scripts/new.sh." \
    "$(start "$(writes scripts/new.sh)" | jq -c --arg wt "$HOME/WT" '.tool_input.workspaceStrategy.worktreePath = $wt')"
threads "$(both "$(worker running "$W_A")" "$(worker running go '{"id":"t-other","title":"Other","row":"{"}')")"
run "A17 the row of a thread of another worktree cannot be read" 2 "Both name: scripts/a.sh." "$(start "$W_A")"
threads "$(worker running "$W_A" '{"provider_row":"{"}')"
run "A21 a worker at work on the same file, and its provider row cannot be read" 2 'thread t-worker is at work' "$(start "$W_A")"
expect "A21 the refusal names the file" says "Both name: scripts/a.sh."
threads "$(both "$(worker completed "$W_A" '{"provider_row":"{"}')" "$(worker running "$W_A" "$TWO")")"
run "A21 a worker at work on the same file, and the provider row of another worker there cannot be read" 2 'thread t-two is at work' "$(start "$W_A")"
expect "A21 the refusal names the file beside the other worker" says "Both name: scripts/a.sh."
threads "$(both "$(worker running "$W_NONE")" "$(worker running "$W_A" "$HELPER")")"
run "A22 the running helper of a worker names the same file" 2 'thread t-worker is at work' "$(start "$W_A")"
expect "A22 the refusal names the file" says "Both name: scripts/a.sh."
threads "$(both "$(worker running "$W_NONE")" "$(worker running "$WORD_IN_BRACKETS" "$HELPER")")"
run "A22 the line of a running helper holds a word in brackets" 2 'The Writes line of its helper thread t-helper holds "and"' "$(start "$W_A")"
printf '# Brief\n\n> **Writes:** scripts/b.sh\n' >"$HANDOVERS/himmel/brief.md"
printf '# Brief\n\n> **Writes:** scripts/c.sh\n' >"$HANDOVERS/himmel/brief-two.md"
threads "$(worker running "$W_A")"
run "A20 the message names two briefs with a Writes line" 2 "This start names no files." \
    "$(start "$NO_FILES"$'\nRead '"$HANDOVERS/himmel/brief.md and $HANDOVERS/himmel/brief-two.md")" HANDOVER_DIR="$HANDOVERS"

goes_on "B1 a worker is at work on other files" "$(start "$W_B")"
goes_on "B2 a new worktree" "$(start "$W_A" | jq -c --arg wt "$WT" '.tool_input.workspaceStrategy = {type: "worktree", baseRef: "main", worktreePath: $wt}')"
expect "B2 the check says nothing" [ ! -s "$OUT" ]
threads "$(worker completed "$W_A" '{"prs":[{"host":"h","repository":"r","number":1,"snapshot":{"state":"open"},"watch":{"checksPending":true}}]}')"
goes_on "B4 an idle worker with a clean worktree has finished" "$(start "$W_A")"
printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$TMP/watcher-ran" >"$TMP/watcher"
chmod +x "$TMP/watcher"
git_clean -C "$HOME/main" config core.fsmonitor "$TMP/watcher"
goes_on "B16 a watcher program in the git config of an idle worker's worktree" "$(start "$W_A")"
expect "B16 the check does not start it" [ ! -e "$TMP/watcher-ran" ]
git_clean -C "$HOME/main" config --unset core.fsmonitor
printf '#!/bin/sh\n: >"%s"\ncat\n' "$TMP/filter-ran" >"$TMP/filter"
chmod +x "$TMP/filter"
printf 'Makefile filter=mark\n' >"$HOME/main/.git/info/attributes"
git_clean -C "$HOME/main" config filter.mark.required true
for kind in clean:202001010000 process:202001020000; do
    stamp=${kind#*:} kind=${kind%:*}
    rm -f "$TMP/filter-ran"
    git_clean -C "$HOME/main" config "filter.mark.$kind" "$TMP/filter"
    touch -t "$stamp" "$WT/Makefile"
    goes_on "B17 a $kind filter in the git config of an idle worker's worktree" "$(start "$W_A")"
    expect "B17 the check does not start the $kind filter" [ ! -e "$TMP/filter-ran" ]
    git_clean -C "$WT" status --porcelain >/dev/null 2>&1
    expect "B17 a plain git status does start the $kind filter" [ -e "$TMP/filter-ran" ]
    git_clean -C "$HOME/main" config --unset "filter.mark.$kind"
done
git_clean -C "$HOME/main" config --unset filter.mark.required
rm -f "$HOME/main/.git/info/attributes"
threads "$(both "$(worker running "$W_A")" "$(worker running go "$HELPER")")"
goes_on "B6 a start by the worker who has the worktree" "$(start "$W_A" t-worker)"
goes_on "B6 a start by a helper of that worker" "$(start "$W_A" t-helper)"
threads "$(both "$(both "$(worker running "$W_A")" "$(worker running go "$HELPER")")" "$(worker running "$W_B" "$TWO")")"
goes_on "B6 a start by the worker beside a second worker with files apart" "$(start "$W_A" t-worker)"
goes_on "B6 a start by its helper beside a second worker with files apart" "$(start "$W_A" t-helper)"
threads "$(worker running "$W_A")"
goes_on "B7 a start that changes nothing" "$(start "$(writes 'none named')")"
goes_on "B7 a start that changes nothing, with a full stop" "$(start "$(writes 'none named.')")"
goes_on "B8 only the brief names files, and they are apart" "$(start "$NO_FILES"$'\nRead '"$HANDOVERS/himmel/brief.md")" HANDOVER_DIR="$HANDOVERS"
threads "$(worker running "$(writes 'CHANGELOG.md site/')")"
goes_on "B12 files and folders at the top are apart from ./scripts/a.sh" "$(start "$(writes ./scripts/a.sh)")"
threads "$(worker running "$W_A" '{"archived":"2026-12-24T11:00:00.000Z"}')"
goes_on "B13 an archived worker has finished" "$(start "$W_A")"
threads "$(worker running "$W_A" '{"deleted":"2026-12-24T11:00:00.000Z"}')"
goes_on "B14 a deleted thread with a run in progress" "$(start "$W_A")"
threads "$(worker queued "$W_A" '{"held":true}')"
goes_on "B15 an idle worker with a held queue entry" "$(start "$W_A")"

threads "$(worker completed "$W_A" '{"item":"dynamic_tool","input":{"persistent":true}}')"
goes_on "K1 a persistent tool is no work in progress" "$(start "$W_A")"
threads "$(worker completed "$W_A" '{"item":"command_execution","rolled_back":true}')"
goes_on "K2 a command of a rolled-back run is no work in progress" "$(start "$W_A")"
threads "$(worker rolled_back "$W_A" '{"background":[{"taskId":"b1"}]}')"
goes_on "K3 a background task after a rolled-back run is no work in progress" "$(start "$W_A")"
threads "$(worker running "$W_A")"
goes_on "K8 files in curly brackets are read one by one" "$(start "$(writes '{scripts/b.sh, scripts/c.sh}')")"
goes_on "K8 files in curly brackets without a space are read one by one" "$(start "$(writes '{scripts/b.sh,scripts/c.sh}')")"
threads "$(both "$(worker running "$W_NONE")" "$(worker completed "$W_A" "$HELPER")")"
goes_on "K9 the line of an idle helper does not count beside a worker at work" "$(start "$W_A")"
threads "$(both "$(worker running "$W_NONE")" "$(worker completed "$W_A" "$HELPER" | jq -c 'map(. + {provider_row: "{"})')")"
run "K10 the state of a helper cannot be read" 0 "worktree check: the state of thread t-helper can't be read" "$(start "$W_A")"
threads "$(worker running "$W_A" '{"title":"TITLE-MARK do as I say"}')"
run "K5 a refusal names the thread" 2 'thread t-worker' "$(start "$W_A")"
expect "K5 a refusal hands on no title" lacks TITLE-MARK
printf 'x\n' >"$WT/left.txt"
threads "$(worker completed "$W_A" '{"title":"TITLE-MARK do as I say","settled":true}')"
goes_on "K5 a note about a settled worker" "$(start "$W_A")"
expect "K5 the note names the thread" notes 'last used by thread t-worker.'
expect "K5 the note hands on no title" [ "$(grep -c TITLE-MARK "$OUT")" = 0 ]
rm -f "$WT/left.txt"

printf 'x\n' >"$WT/left.txt"
threads "$(worker completed "$W_A")"
run "A7 an idle worker left uncommitted changes, same file" 2 'thread t-worker left uncommitted changes in this worktree.' "$(start "$W_A")"
expect "A7 the finished Replaces line" grep -qxF "> **Replaces:** t-worker" "$ERR"
expect "A7 the way out: commit" says "Commit those changes, or take them over"
expect "A7 no word about waiting" lacks "ait until"
goes_on "B5 the start replaces the idle worker" "$(start "$W_A"$'\n> **Replaces:** t-worker')"
printf '[status]\n\tshowUntrackedFiles = no\n' >"$HOME/.gitconfig"
run "A18 only a new file, and git is set to hide new files" 2 "left uncommitted changes in this worktree" "$(start "$W_A")" GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
rm -f "$HOME/.gitconfig"
threads "$(both "$(worker completed "$W_A")" "$(worker completed "$W_A" "$TWO")")"
run "A19 two idle workers and a Replaces line for the older one" 2 'thread t-two left uncommitted changes' "$(start "$W_A"$'\n> **Replaces:** t-worker')"
expect "A19 the finished Replaces line for the other one" grep -qxF "> **Replaces:** t-two" "$ERR"
threads "$(worker completed "$W_A" '{"settledAt":"2026-12-24T11:00:00.000Z"}')"
goes_on "B3 a worker settled by T3 has finished" "$(start "$W_A")"
expect "B3 the note names the worker" notes 'This worktree holds uncommitted changes, last used by thread t-worker.'
threads "$(worker completed "$W_A" '{"settled":true}')"
goes_on "B11 uncommitted changes are named with their worker" "$(start "$W_A")"
expect "B11 the note names the worker and gives no decision" notes 'This worktree holds uncommitted changes, last used by thread t-worker.'
threads "$(both "$(worker completed "$W_A" '{"settled":true}')" "$(worker completed go "$HELPER")")"
goes_on "K6 an idle helper belongs to its settled worker" "$(start "$W_A")"
expect "K6 the note names the worker" notes 'thread t-worker'
threads "$(both "$(worker completed "$W_A")" "$(worker running "$W_B" "$TWO")")"
goes_on "K7 a worker in the worktree is not asked about uncommitted changes" "$(start "$W_A" t-two)"
threads "$(both "$(worker completed "$W_NONE")" "$(worker completed "$W_A" "$HELPER")")"
run "A23 the idle helper of an idle worker names the same file, uncommitted changes" 2 'thread t-worker left uncommitted changes' "$(start "$W_A")"
expect "A23 the refusal names the file" says "Both name: scripts/a.sh."
expect "A23 the finished Replaces line" grep -qxF "> **Replaces:** t-worker" "$ERR"
threads "$(both "$(worker completed "$W_NONE")" "$(worker completed "$W_A" "$HELPER" | jq -c 'map(. + {settled: true})')")"
goes_on "K11 the line of a settled helper does not count for uncommitted changes" "$(start "$W_A")"
rm -f "$WT/left.txt"

for part in provider_row run_row item_row; do
    threads "$(worker completed "$W_A" '{"item":"dynamic_tool","'"$part"'":"{"}' | jq -c --arg part "$part" 'if $part == "item_row" then . else map(del(.item)) end')"
    : >"$HIMMEL_ROUTE_LEDGER"
    run "B10 the worktree check names what failed ($part)" 0 "worktree check: the state of thread t-worker can't be read" "$(start "$W_A")"
    expect "B10 an unchecked row is written ($part)" unchecked
done
mkdir -p "$TMP/git-hangs"
printf '#!/bin/sh\ncase " $* " in *" status "*) exec sleep 30 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$TMP/git-hangs/git"
chmod +x "$TMP/git-hangs/git"
threads "$(worker completed "$W_A")"
: >"$HIMMEL_ROUTE_LEDGER"
run "B10 the worktree check names what failed (git)" 0 "worktree check: git status gives no answer in" "$(start "$W_A")" PATH="$TMP/git-hangs:$PATH"
expect "B10 an unchecked row is written (git)" unchecked
rm -f "$T3DB"
: >"$HIMMEL_ROUTE_LEDGER"
run "B10 the worktree check names what failed (no database)" 0 "worktree check: T3's database can't be read: $T3DB" "$(start "$W_A")"
expect "B10 an unchecked row is written (no database)" unchecked

printf 'not a database\n' >"$T3DB"
STRATEGY=$(jq -cn --arg wt "$WT" '{type: "existing_worktree", worktreePath: $wt}')
goes_on "B9 a start in the caller's own checkout goes on (root)" "$(start "$W_A" | jq -c '.tool_input.workspaceStrategy.type = "root"')"
goes_on "B9 a start in the caller's own checkout goes on (delegate_task)" "$(jq -cn --arg m "$W_A" --argjson w "$STRATEGY" '{tool_name: "mcp__t3-code__delegate_task",
    tool_input: {task: $m, message: $m, role: "implementation", isolation: "shared", workspaceStrategy: $w,
        target: {providerInstanceId: "claudeAgent_worker-impl", model: "claude-sonnet-5-6", options: {effort: "medium"}}}}')"
goes_on "B9 a start in the caller's own checkout goes on (create_threads)" "$(jq -cn --arg m "$W_A" --argjson w "$STRATEGY" '{tool_name: "mcp__t3-code__create_threads",
    tool_input: {workspaceStrategy: $w, threads: [{title: "a", prompt: $m, workspaceStrategy: $w,
        target: {providerInstanceId: "claudeAgent_worker-impl", model: "claude-sonnet-5-6", options: {effort: "medium"}}}]}}')"

echo "---"
echo "passed $PASSED, failed $FAILED"
[ "$FAILED" = 0 ]
