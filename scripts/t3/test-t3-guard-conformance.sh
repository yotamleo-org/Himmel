#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
[ "$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" -ef "$REPO" ] \
    || { echo "precondition: $REPO is not the top of a git checkout" >&2; exit 1; }

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/override-env.sh"
scrub_override_env
unset CLAUDE_GLM_CONFIG_DIR HIMMEL_MAINTAINER_ACTION HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER T3M_DB

TMP="$(mktemp -d "${TMPDIR:-/tmp}/t3-guard-conformance.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export RUN_HOOK_CHAIN_RUN_LOG="$TMP/hook-runs.jsonl"
export RUN_HOOK_CHAIN_SKIP_LOG="$TMP/hook-skips.jsonl"
export HIMMEL_ANTIGRAVITY_PROJECT_DIR="$REPO"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export HIMMEL_ROUTE_CLASS=himmel-code
export T3CODE_HOME="$TMP/t3home"
mkdir -p "$HOME/.himmel" "$T3CODE_HOME/userdata" "$TMP/bin"
printf '{"providerInstances":{"claudeBypass":{"driver":"claudeAgent","environment":[{"name":"AGENTS_MD_OK","value":"1"}]}}}\n' > "$T3CODE_HOME/userdata/settings.json"

cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"state":"OPEN","mergeStateStatus":"BLOCKED","reviewDecision":""}\n'
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

run_claude() {
    local guard="$1" tool="$2" args="$3" expect="$4" label="$5" want="${6:-}"
    local payload out rc
    payload="$(jq -cn --arg t "mcp__t3-code__$tool" --argjson a "$args" \
        '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:"/tmp"}')"
    out="$(printf '%s' "$payload" | bash "$REPO/scripts/hooks/$guard" 2>&1)"; rc=$?
    if [ "$expect" = "deny" ]; then
        if [ "$rc" -eq 2 ] && grep -qF -- "$want" <<<"$out"; then ok "claude: $label"; else bad "claude: $label (rc=$rc out=$out)"; fi
    else
        if [ "$rc" -eq 0 ]; then ok "claude: $label"; else bad "claude: $label (rc=$rc out=$out)"; fi
    fi
}

run_codex() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}"
    local full_tool="${6:-mcp__t3_code__}$tool"
    local cmds="" cmd="" payload="" out="" rc=0 dec="" denied=0
    cmds="$(TOOL_NAME="$full_tool" HOOKS_FILE="$REPO/.codex/hooks.json" node -e '
const fs = require("fs");
const h = JSON.parse(fs.readFileSync(process.env.HOOKS_FILE, "utf8")).hooks || {};
const t = process.env.TOOL_NAME;
for (const b of h.PreToolUse || []) {
  const m = String(b.matcher || "");
  if (!m || m === ".*" || m === "*") continue;
  if (new RegExp("^(?:" + m + ")$").test(t)) {
    for (const e of b.hooks || []) if (e.command) console.log(e.command);
  }
}
')" || { bad "codex: $label (failed to parse .codex/hooks.json)"; return; }
    if [ -z "$cmds" ]; then
        if [ "$expect" = "deny" ]; then bad "codex: $label (no matching PreToolUse hook)"; else ok "codex: $label"; fi
        return
    fi
    payload="$(jq -cn --arg t "$full_tool" --argjson a "$args" \
        '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:"/tmp"}')"
    while IFS= read -r cmd; do
        [ -n "$cmd" ] || continue
        out="$(cd "$REPO" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REPO" env -u BASH_ENV bash -c "$cmd" 2>"$TMP/codex.err")"; rc=$?
        if [ "$rc" -ne 0 ]; then
            bad "codex: $label (rc=$rc out=$out err=$(cat "$TMP/codex.err"))"
            return
        fi
        if [ -n "$out" ]; then
            if ! dec="$(printf '%s' "$out" | jq -r 'if type == "object" then (.hookSpecificOutput.permissionDecision // "") else error("expected object") end' 2>/dev/null)"; then
                bad "codex: $label (malformed adapter JSON: out=$out err=$(cat "$TMP/codex.err"))"
                return
            fi
            if [ "$dec" = "deny" ]; then
                denied=1
                break
            fi
        fi
    done <<< "$cmds"
    if [ "$expect" = "deny" ]; then
        if [ "$denied" -eq 1 ] && grep -qF -- "$want" <<<"$out"; then ok "codex: $label"; else bad "codex: $label (expected deny; rc=$rc out=$out err=$(cat "$TMP/codex.err"))"; fi
    else
        if [ "$denied" -eq 0 ]; then ok "codex: $label"; else bad "codex: $label (unexpected deny; out=$out)"; fi
    fi
}

AGY_HOOKS_REL="$(jq -r '.hook_config // empty' "$REPO/scripts/harnesses/antigravity.json")"
AGY_ADAPTER_REL="$(jq -r '.adapter // empty' "$REPO/scripts/harnesses/antigravity.json")"
AGY_PRE_CMD="$(jq -r '[.. | objects | .PreToolUse? // empty | .[] | select(.matcher == "*") | .hooks[]?.command // empty] | first // empty' "$REPO/$AGY_HOOKS_REL")"
CLAUDE_HOOKS_REL="$(jq -r '.hook_config // empty' "$REPO/scripts/harnesses/claude.json")"

run_antigravity() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}" extra="${6:-.}" raw_tool="mcp_t3-code_$1"
    case "$tool" in invoke_subagent) raw_tool="invoke_subagent" ;; esac
    local payload out rc dec
    if [[ "$AGY_PRE_CMD" != *"$AGY_ADAPTER_REL\" --event PreToolUse"* ]]; then
        bad "antigravity: $label ($AGY_HOOKS_REL PreToolUse * does not invoke $AGY_ADAPTER_REL --event PreToolUse)"
        return
    fi
    payload="$(jq -cn --arg t "$raw_tool" --argjson a "$args" --arg cwd "$TMP" --arg ws "$REPO" '{
        hookEventName:"PreToolUse",
        conversationId:"conf-1",
        cwd:$cwd,
        workspacePaths:[$ws],
        toolCall:{id:"call_conf",name:$t,args:$a}
    }' | jq -c "$extra")"
    out="$(printf '%s' "$payload" | bash "$REPO/$AGY_ADAPTER_REL" --event PreToolUse 2>"$TMP/agy.err")"; rc=$?
    if [ "$expect" = "deny" ]; then
        dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null || true)"
        if [ "$rc" -eq 0 ] && [ "$dec" = "deny" ] && grep -qF -- "$want" <<<"$out"; then ok "antigravity: $label"; else bad "antigravity: $label (rc=$rc out=$out err=$(cat "$TMP/agy.err"))"; fi
    else
        if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "antigravity: $label"; else bad "antigravity: $label (rc=$rc out=$out err=$(cat "$TMP/agy.err"))"; fi
    fi
}

run_grok() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}"
    local name payload out rc
    name="$(jq -r --arg t "$tool" '.tool_map.mcp_prefix | sub("<server>"; "t3-code") | sub("<tool>"; $t)' "$REPO/scripts/harnesses/grok.json")"
    payload="$(jq -cn --arg t "$name" --argjson a "$args" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:"/tmp"}')"
    out="$(printf '%s' "$payload" | bash "$REPO/marketplace/plugins/himmel-guard/hooks/translate-tool-call.sh" "$REPO/scripts/hooks/guard-t3-thread-tools.sh" 2>&1)"; rc=$?
    if [ "$expect" = "deny" ]; then
        if [ "$rc" -eq 2 ] && grep -qF -- "$want" <<<"$out"; then ok "grok: $label"; else bad "grok: $label (rc=$rc out=$out)"; fi
    else
        if [ "$rc" -eq 0 ]; then ok "grok: $label"; else bad "grok: $label (rc=$rc out=$out)"; fi
    fi
}

run_cursor() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}"
    local payload out rc
    payload="$(jq -cn --arg t "mcp__t3-code__$tool" --argjson a "$args" '{hook_event_name:"preToolUse",tool_name:$t,tool_input:$a,cwd:"/tmp"}')"
    out="$(printf '%s' "$payload" | bash "$REPO/scripts/hooks/guard-t3-thread-tools.sh" 2>&1)"; rc=$?
    if [ "$expect" = "deny" ]; then
        if [ "$rc" -eq 2 ] && grep -qF -- "$want" <<<"$out"; then ok "cursor: $label"; else bad "cursor: $label (rc=$rc out=$out)"; fi
    else
        if [ "$rc" -eq 0 ]; then ok "cursor: $label"; else bad "cursor: $label (rc=$rc out=$out)"; fi
    fi
}

claude_cmds_for_tool() {
    local full_tool="$1" cache="$TMP/claude-cmds-${1//[^A-Za-z0-9_.-]/_}"
    if [ -f "$cache" ]; then
        cat "$cache" # read-sink-ok: reads this suite's own parsed hook command cache under $TMP
        return 0
    fi
    if [ -f "$REPO/$CLAUDE_HOOKS_REL" ]; then
        TOOL_NAME="$full_tool" HOOKS_FILE="$REPO/$CLAUDE_HOOKS_REL" node -e '
const fs = require("fs");
const h = JSON.parse(fs.readFileSync(process.env.HOOKS_FILE, "utf8")).hooks || {};
const t = process.env.TOOL_NAME;
for (const b of h.PreToolUse || []) {
  const m = String(b.matcher || "");
  if (!m || m === ".*" || m === "*") continue;
  if (new RegExp("^(?:" + m + ")$").test(t)) {
    for (const e of b.hooks || []) {
      const c = String(e.command || "");
      if (!c || c.includes("session-run-hook.ts") || c.includes("record-subagent-state.sh")) continue;
      console.log(c);
    }
  }
}
' >"$cache" || return 1
    else
        return 1
    fi
    cat "$cache" # read-sink-ok: reads this suite's own parsed hook command cache under $TMP
}

run_claude_chain() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}" extra="${6:-.}"
    local full_tool="mcp__t3-code__$tool"
    case "$tool" in Agent) full_tool="Agent" ;; esac
    local cmds="" cmd="" payload="" out="" rc=0
    if ! cmds="$(claude_cmds_for_tool "$full_tool")"; then
        bad "claude: $label (failed to resolve $CLAUDE_HOOKS_REL)"
        return
    fi
    if [ -z "$cmds" ]; then
        if [ "$expect" = "deny" ]; then bad "claude: $label (no matching PreToolUse hook in $CLAUDE_HOOKS_REL)"; else ok "claude: $label"; fi
        return
    fi
    payload="$(jq -cn --arg t "$full_tool" --argjson a "$args" --arg cwd "$TMP" \
        '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:$cwd}' | jq -c "$extra")"
    while IFS= read -r cmd; do
        [ -n "$cmd" ] || continue
        out="$(cd "$REPO" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REPO" env -u BASH_ENV bash -c "$cmd" 2>&1)"; rc=$?
        [ "$rc" -eq 0 ] || break
    done <<< "$cmds"
    if [ "$expect" = "deny" ]; then
        if [ "$rc" -eq 2 ] && grep -qF -- "$want" <<<"$out"; then ok "claude: $label"; else bad "claude: $label (rc=$rc out=$out)"; fi
    else
        if [ "$rc" -eq 0 ]; then ok "claude: $label"; else bad "claude: $label (rc=$rc out=$out)"; fi
    fi
}

run_harness() {
    local id="$1"; shift
    case "$id" in
        claude) run_claude_chain "$@" ;;
        codex) run_codex "$@" ;;
        antigravity) run_antigravity "$@" ;;
        grok) run_grok "$@" ;;
        cursor) run_cursor "$@" ;;
        *) bad "$id: the registry names a harness this suite has no runner for" ;;
    esac
}

HARNESS_IDS=""
for f in "$REPO"/scripts/harnesses/*.json; do
    case "$f" in */harness.schema.json) continue ;; esac
    HARNESS_IDS="$HARNESS_IDS $(jq -r '.id' "$f")"
done
if [ "$HARNESS_IDS" = " antigravity claude codex cursor grok" ]; then ok "the registry names the five harnesses"; else bad "unexpected registry harnesses:$HARNESS_IDS"; fi

ARGS_BYPASS='{"title":"Work","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}'
ARGS_CHIEF_TITLE='{"action":"rename","title":"ops-chief"}'
ARGS_UNWATCH_OPEN='{"url":"https://github.com/o/r/pull/123"}'
ARGS_BENIGN='{"toolSummary":"Read env"}'
ARGS_SEND='{"threadId":"thread-1","message":"hello"}'

echo "== T3 guard conformance: claude =="
run_claude guard-t3-thread-tools.sh t3_thread_launch "$ARGS_BYPASS" deny "bypass instance denied" "carries a himmel bypass flag"
run_claude guard-t3-thread-tools.sh t3_thread_update "$ARGS_CHIEF_TITLE" deny "-chief title denied"
run_claude block-t3code-unwatch-open-pr.sh unwatch_pull_request "$ARGS_UNWATCH_OPEN" deny "unwatch OPEN PR denied"
run_claude guard-t3-thread-tools.sh t3_environment_read "$ARGS_BENIGN" allow "benign T3 read allowed"

echo "== T3 guard conformance: codex =="
run_codex t3_thread_launch "$ARGS_BYPASS" deny "bypass instance denied" "carries a himmel bypass flag"
run_codex t3_thread_update "$ARGS_CHIEF_TITLE" deny "-chief title denied"
run_codex unwatch_pull_request "$ARGS_UNWATCH_OPEN" deny "unwatch OPEN PR denied"
run_codex t3_environment_read "$ARGS_BENIGN" allow "benign T3 read allowed"
run_codex delegate_task '{"task":"x","target":{"providerInstanceId":"claudeBypass"}}' deny "direct-server bypass instance denied" "carries a himmel bypass flag" mcp__t3_code_direct__

echo "== T3 guard conformance: antigravity =="
run_antigravity t3_thread_launch "$ARGS_BYPASS" deny "bypass instance denied" "carries a himmel bypass flag"
run_antigravity t3_thread_update "$ARGS_CHIEF_TITLE" deny "-chief title denied"
run_antigravity unwatch_pull_request "$ARGS_UNWATCH_OPEN" deny "unwatch OPEN PR denied"
run_antigravity t3_environment_read "$ARGS_BENIGN" allow "benign T3 read allowed"
run_antigravity t3_thread_send "$ARGS_SEND" allow "send to an existing thread allowed"

echo "== T3 launch verdicts: an agent launches onto every harness, complete descriptor or not =="
routed_launch_for_harness() {
    local target="$1" d="$REPO/scripts/harnesses/$1.json"
    case "$target" in
        claude) jq -c '{title:"Work",message:"ROUTE: research",modelSelection:{instanceId:.t3.instance_ids[0],model:"claude-sonnet-5-6",options:[{id:"effort",value:"medium"}]}}' "$d" ;;
        codex) jq -c '{title:"Work",message:"ROUTE: research",modelSelection:{instanceId:.t3.instance_ids[0],model:"gpt-6.2-sol",options:[{id:"reasoningEffort",value:"medium"}]}}' "$d" ;;
        antigravity) jq -c '{title:"Work",message:"ROUTE: research",modelSelection:{instanceId:.t3.instance_ids[0],model:"gemini-4-neon",options:[{id:"thought_level",value:"medium"}]}}' "$d" ;;
        grok) jq -c '{title:"Work",message:"ROUTE: research",modelSelection:{instanceId:.t3.instance_ids[0],model:"grok-4.7"}}' "$d" ;;
        *) jq -c '{title:"Work",message:"ROUTE: research",modelSelection:{instanceId:.t3.instance_ids[0],model:"m"}}' "$d" ;;
    esac
}
for id in $HARNESS_IDS; do
    args="$(routed_launch_for_harness "$id")"
    for from in $HARNESS_IDS; do
        run_harness "$from" t3_thread_launch "$args" allow "launch onto $id allowed"
    done
done
for from in claude codex antigravity; do
    run_harness "$from" t3_thread_launch '{"title":"Work","message":"go","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"high"}]}}' deny "unrouted launch denied on $from" "has no route"
    run_harness "$from" t3_thread_launch '{"title":"Work","message":"ROUTE: design","modelSelection":{"instanceId":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}' deny "Carbon on Grok denied on $from" "Grok provider uses Grok models (grok-*) only"
    run_harness "$from" t3_thread_launch '{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"grok","model":"composer-2.5"}}' deny "Composer on Grok denied on $from" "Grok provider uses Grok models (grok-*) only"
    run_harness "$from" delegate_task '{"task":"ROUTE: design\nRETASK CHANNEL: R-7c41d9e2a0b6","role":"design","target":{"driverKind":"antigravity","providerInstanceId":"antigravity_worker","model":"claude-opus-5-5","options":[{"id":"thought_level","value":"high"}]}}' allow "ranked claude-opus-5-5 via driverKind antigravity allowed on design on $from"
    run_harness "$from" delegate_task '{"task":"ROUTE: design","role":"design","target":{"driverKind":"antigravity","providerInstanceId":"antigravity_worker","model":"claude-sonnet-5-5","options":[{"id":"thought_level","value":"high"}]}}' deny "claude-sonnet-5-5 via driverKind antigravity denied on design on $from" "gemini-4-carbon"
    run_harness "$from" delegate_task '{"task":"ROUTE: design","role":"design","modelSelection":{"instanceId":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]},"target":{"providerInstanceId":"grok","driverKind":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}' deny "decoy modelSelection cannot shadow target grok on $from" "Grok provider uses Grok models (grok-*) only"
    run_harness "$from" create_threads '{"threads":[{"title":"Work","message":"ROUTE: research","prompt":"unrouted instructions","target":{"providerInstanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}]}' deny "decoy create_threads message cannot shadow unrouted prompt on $from" "has no route"
done

echo "== Cross-harness real-wiring: a leaf caller may delegate (no leaf rule) =="
CLAUDE_LEAF_TP="$TMP/claude-leaf-transcript.jsonl"
printf '{"type":"user","message":{"role":"user","content":"ROUTE: extract\\nextract items"}}\n{"type":"assistant","message":{"role":"assistant","model":"claude-haiku-5-5","content":[{"type":"text","text":"working"}]}}\n' >"$CLAUDE_LEAF_TP"
run_claude_chain t3_thread_launch '{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"claudeAgent","model":"claude-sonnet-5-6","options":[{"id":"effort","value":"medium"}]}}' allow "Haiku transcript caller allowed on T3 launch via wired settings" "" ".transcript_path = \"$CLAUDE_LEAF_TP\""
run_claude_chain Agent '{"description":"sub","prompt":"ROUTE: research\nx","subagent_type":"Explore","model":"sonnet"}' allow "Haiku transcript caller allowed on native Agent via wired settings" "" ".transcript_path = \"$CLAUDE_LEAF_TP\""
HW_MISSING=""
for t in Agent mcp__t3-code__t3_thread_launch mcp__t3-code__create_threads mcp__t3-code__delegate_task; do
    grep -E '^disallowedTools:' "$REPO/.claude/agents/haiku-worker.md" | grep -E "(^|[ ,:])$t([ ,]|$)" >/dev/null || HW_MISSING="$HW_MISSING $t"
done
if [ -z "$HW_MISSING" ]; then
    ok "claude: haiku-worker.md disallows Agent and all three T3 launch tools"
else
    bad "claude: haiku-worker.md disallowedTools is missing:$HW_MISSING"
fi

CODEX_LUNA_LAUNCH='{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}'
CODEX_MCP_PAYLOAD="$(jq -cn --argjson a "$CODEX_LUNA_LAUNCH" --arg d "$TMP" '{hook_event_name:"PreToolUse",model:"gpt-6-luna",permission_mode:"default",session_id:"cx-1",turn_id:"t-1",transcript_path:null,tool_use_id:"tu-1",tool_name:"mcp__t3_code__t3_thread_launch",tool_input:$a,cwd:$d}')"
CODEX_MCP_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command' "$REPO/.codex/hooks.json")"
CODEX_MCP_OUT="$(cd "$REPO" && printf '%s' "$CODEX_MCP_PAYLOAD" | CLAUDE_PROJECT_DIR="$REPO" env -u BASH_ENV bash -c "$CODEX_MCP_CHAIN" 2>"$TMP/codex-leaf.err")"; CODEX_MCP_RC=$?
if [ -n "$CODEX_MCP_CHAIN" ] && [ "$CODEX_MCP_RC" = 0 ] && ! grep -qF '"permissionDecision":"deny"' <<<"$CODEX_MCP_OUT"; then
    ok "codex: gpt-6-luna pre-tool-use model may use T3 launch via wired .codex/hooks.json"
else
    bad "codex: gpt-6-luna T3 launch denied ($CODEX_MCP_OUT)"
fi
CODEX_SPAWN_PAYLOAD="$(jq -cn --arg d "$TMP" '{hook_event_name:"PreToolUse",model:"gpt-6-luna",permission_mode:"default",session_id:"cx-2",turn_id:"t-1",transcript_path:null,tool_use_id:"tu-2",tool_name:"spawn_agent",tool_input:{message:"subtask"},cwd:$d}')"
CODEX_SPAWN_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Agent|spawn_agent") | .hooks[0].command' "$REPO/.codex/hooks.json")"
CODEX_SPAWN_OUT="$(cd "$REPO" && printf '%s' "$CODEX_SPAWN_PAYLOAD" | CLAUDE_PROJECT_DIR="$REPO" env -u BASH_ENV bash -c "$CODEX_SPAWN_CHAIN" 2>"$TMP/codex-spawn.err")"; CODEX_SPAWN_RC=$?
if [ -n "$CODEX_SPAWN_CHAIN" ] && [ "$CODEX_SPAWN_RC" = 0 ] && ! grep -qF '"permissionDecision":"deny"' <<<"$CODEX_SPAWN_OUT"; then
    ok "codex: gpt-6-luna pre-tool-use model may use spawn_agent via wired .codex/hooks.json"
else
    bad "codex: gpt-6-luna spawn_agent denied ($CODEX_SPAWN_OUT)"
fi

mkdir -p "$TMP/agy-leaf-logs"
AGY_LEAF_TP="$TMP/agy-leaf-logs/transcript.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>rules\\n<truncated 4096 bytes>\\ntail</USER_REQUEST>","truncated_fields":["content"]}\n' >"$AGY_LEAF_TP"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\n<t3_code_instructions>rules</t3_code_instructions>\\n\\n<user_request>\\n[T3 Code: the agent in T3 thread \\"mcp:launch:1\\" sent this message, not the user.]\\n\\nAct as the implementation sub-agent for this task.\\n\\nROUTE: extract\\nextract rows</user_request>\\n</USER_REQUEST>"}\n' >"$TMP/agy-leaf-logs/transcript_full.jsonl"
AGY_STD_TP="$TMP/agy-std-transcript.jsonl"
printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T00:00:00Z","content":"<USER_REQUEST>\\nROUTE: research\\nsurvey files</USER_REQUEST>"}\n' >"$AGY_STD_TP"
run_antigravity t3_thread_launch '{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}' allow "medium Helium on leaf ROUTE extract allowed on T3 launch" "" ".modelName = \"gemini-helium-tiered-medium\" | .transcriptPath = \"$AGY_LEAF_TP\""
run_antigravity invoke_subagent '{"TypeName":"research","Role":"Reader","Prompt":"read"}' allow "medium Helium on leaf ROUTE extract allowed on invoke_subagent" "" ".modelName = \"gemini-helium-tiered-medium\" | .transcriptPath = \"$AGY_LEAF_TP\""
run_antigravity t3_thread_launch '{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"medium"}]}}' allow "medium Helium on standard ROUTE research allowed on T3 launch" "" ".modelName = \"gemini-helium-tiered-medium\" | .transcriptPath = \"$AGY_STD_TP\""
run_antigravity invoke_subagent '{"TypeName":"research","Role":"Reader","Prompt":"read"}' allow "medium Helium on standard ROUTE research allowed on invoke_subagent" "" ".modelName = \"gemini-helium-tiered-medium\" | .transcriptPath = \"$AGY_STD_TP\""

echo "== T3 tool parity: every tool gets the same verdict on every registry harness =="
for tool in t3_thread_send t3_thread_transfer t3_thread_search t3_thread_list t3_thread_read \
            t3_environment_read t3_project_list t3_project_read pull_request_read \
            ci_logs ci_rerun read_issue create_issue preview_open schedule_task \
            send_to_user html_preview html_render; do
    for id in $HARNESS_IDS; do
        run_harness "$id" "$tool" "$ARGS_SEND" allow "$tool benign call allowed"
    done
done

echo "== T3 pull-request tools: create, review and merge are refused on every registry harness and name the gated route =="
POLICY="$REPO/scripts/guardrails/mcp-policy.json"
SHA40=0123456789abcdef0123456789abcdef01234567
PRM1='{"number":7,"expectedHeadSha":"'$SHA40'"}'
PRM2='{"number":7,"expectedHeadSha":"'$SHA40'","auto":true}'
PRM3='{"number":7,"expectedHeadSha":"'$SHA40'","stack":true}'
PRM4='{"expectedHeadSha":"'$SHA40'"}'
PRC1='{"title":"t","body":"b"}'
PRC2='{"title":"t","body":"b","private":true,"draft":true}'
PRV1='{"number":7,"verdict":"approve","expectedHeadSha":"'$SHA40'"}'
PR_URL='{"url":"https://github.com/o/r/pull/7"}'
for id in $HARNESS_IDS; do
    run_harness "$id" pull_request_merge "$PRM1" deny "PRM-1 pull_request_merge denied" t3-pr-route
    run_harness "$id" pull_request_merge "$PRM1" deny "PRM-1 pull_request_merge names merge-on-green.sh" merge-on-green.sh
    run_harness "$id" pull_request_merge "$PRM2" deny "PRM-2 pull_request_merge with auto denied" t3-pr-route
    run_harness "$id" pull_request_merge "$PRM3" deny "PRM-3 pull_request_merge with stack denied" t3-pr-route
    run_harness "$id" pull_request_merge "$PRM4" deny "PRM-4 pull_request_merge with no number denied" t3-pr-route
    run_harness "$id" pull_request_read '{"number":7}' allow "PRM-T pull_request_read twin allowed"
    run_harness "$id" pull_request_create "$PRC1" deny "PRC-1 pull_request_create denied" t3-pr-route
    run_harness "$id" pull_request_create "$PRC1" deny "PRC-1 pull_request_create names worker-pr-open.sh" worker-pr-open.sh
    run_harness "$id" pull_request_create "$PRC2" deny "PRC-2 pull_request_create private draft denied" t3-pr-route
    run_harness "$id" watch_pull_request "$PR_URL" allow "PRC-T watch_pull_request twin allowed"
    run_harness "$id" link_pull_request "$PR_URL" allow "PRC-T2 link_pull_request twin allowed"
    run_harness "$id" pull_request_review "$PRV1" deny "PRV-1 pull_request_review denied" t3-pr-route
    run_harness "$id" pull_request_review "$PRV1" deny "PRV-1 pull_request_review names gh pr review" "gh pr review"
done
for t in pull_request_merge pull_request_create pull_request_review; do echo "PRF ran: $t (refused rows)"; done
run_codex pull_request_merge "$PRM1" deny "PRD-1 direct-server pull_request_merge denied" t3-pr-route mcp__t3_code_direct__
run_codex pull_request_create "$PRC1" deny "PRD-2 direct-server pull_request_create denied" t3-pr-route mcp__t3_code_direct__
run_claude_chain t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
run_codex t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
run_codex t3_mcp_server_update '{}' deny "PRF direct-server MCP server update refused by policy" 'mcp-policy: refusing' mcp__t3_code_direct__
run_antigravity t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
echo "PRF ran: t3_mcp_server_update (policy refusal rows)"

for tool in $(jq -r '.servers["t3-code"].tools | keys[]' "$POLICY"); do
    case "$tool" in pull_request_create | pull_request_review | pull_request_merge | unwatch_pull_request | t3_mcp_server_update | t3_thread_launch | delegate_task) continue ;; esac
    for id in $HARNESS_IDS; do
        run_harness "$id" "$tool" '{"number":7}' allow "PRF $tool allowed"
    done
    echo "PRF ran: $tool"
done
echo "PRF ran: unwatch_pull_request (its own rows)"
for id in $HARNESS_IDS; do
    run_harness "$id" pull_request_update '{"number":7,"title":"x"}' allow "PRW pull_request_update allowed"
    run_harness "$id" pull_request_respond '{"number":7,"reviewThreadId":"t1","resolved":true}' allow "PRW pull_request_respond resolved allowed"
    run_harness "$id" ci_rerun '{"number":7}' allow "PRW ci_rerun allowed"
done

pro2=$(for v in $HIMMEL_OVERRIDE_ENV_OK_VARS; do [ "$v" = T3_THREAD_TOOLS_OK ] || printf '%s=1 ' "$v"; done)
case " $pro2" in
    *" T3_THREAD_TOOLS_OK="*) bad "PRO-2 the override set holds T3_THREAD_TOOLS_OK" ;;
    *" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 "*) ok "PRO-2 the override set is every other override, HIMMEL_HOOK_INTEGRITY_BYPASS_OK included" ;;
    *) bad "PRO-2 the override set is empty or lacks HIMMEL_HOOK_INTEGRITY_BYPASS_OK: $pro2" ;;
esac
for id in claude codex grok cursor; do
    T3_THREAD_TOOLS_OK=1 run_harness "$id" pull_request_merge "$PRM1" allow "PRO-1 pull_request_merge allowed under T3_THREAD_TOOLS_OK=1"
    T3_THREAD_TOOLS_OK=1 run_harness "$id" pull_request_create "$PRC1" allow "PRO-1 pull_request_create allowed under T3_THREAD_TOOLS_OK=1"
    T3_THREAD_TOOLS_OK=1 run_harness "$id" pull_request_review "$PRV1" allow "PRO-1 pull_request_review allowed under T3_THREAD_TOOLS_OK=1"
    eval "$pro2 run_harness \"\$id\" pull_request_merge \"\$PRM1\" deny \"PRO-2 pull_request_merge denied under every other override\" t3-pr-route"
    eval "$pro2 run_harness \"\$id\" pull_request_create \"\$PRC1\" deny \"PRO-2 pull_request_create denied under every other override\" t3-pr-route"
    eval "$pro2 run_harness \"\$id\" pull_request_review \"\$PRV1\" deny \"PRO-2 pull_request_review denied under every other override\" t3-pr-route"
done
T3_THREAD_TOOLS_OK=1 run_antigravity pull_request_merge "$PRM1" deny "PRO-A pull_request_merge denied, the adapter scrubs T3_THREAD_TOOLS_OK" t3-pr-route

POL_LOG="$TMP/pol-audit.jsonl"
destr=$(jq -r '.servers["t3-code"].tools | to_entries[] | select(.value == "destructive") | .key' "$POLICY")
if grep -qx pull_request_merge <<<"$destr"; then ok "POL-1 the registry classes pull_request_merge destructive"
else bad "POL-1 pull_request_merge is not destructive in the registry: $destr"; fi
for key in t3-code t3_code t3_code_direct; do
    for tool in $destr; do
        expected_rc=2
        expected_verdict=deny
        if jq -e --arg key "$key" --arg tool "$tool" '.servers[$key].allow_destructive | index($tool) != null' "$POLICY" >/dev/null; then
            expected_rc=0
            expected_verdict=allow
        fi
        : > "$POL_LOG"
        pol_out=$(jq -cn --arg t "mcp__${key}__$tool" '{hook_event_name:"PreToolUse",session_id:"pol",tool_name:$t,tool_input:{}}' \
            | MCP_POLICY_AUDIT_LOG="$POL_LOG" bash "$REPO/scripts/hooks/mcp-policy.sh" 2>&1); pol_rc=$?
        if [ "$pol_rc" -eq "$expected_rc" ] && jq -se --arg verdict "$expected_verdict" 'length == 1 and .[0].class == "destructive" and .[0].mode == "enforce" and .[0].verdict == $verdict' "$POL_LOG" >/dev/null 2>&1; then
            ok "POL-1 mcp__${key}__$tool: destructive, enforced, verdict=$expected_verdict"
        else
            bad "POL-1 mcp__${key}__$tool (rc=$pol_rc out=$pol_out audit=$(cat "$POL_LOG"))"
        fi
    done
done
if jq -e '.servers as $s | [$s["t3-code"], $s["t3_code"], $s["t3_code_direct"]] | map({tools, allow_destructive}) | (.[0] != null and .[0] == .[1] and .[1] == .[2])' "$POLICY" >/dev/null; then
    ok "POL-2 the three T3 keys carry the same tools and allow_destructive"
else
    bad "POL-2 the three T3 keys differ"
fi
guard_prefixes=$(sed -n 's/^T3_TOOL_PREFIXES="\(.*\)"$/\1/p' "$REPO/scripts/hooks/guard-t3-thread-tools.sh" | tr ' ' '\n' | sort | tr '\n' ' ')
policy_prefixes=$(jq -r '.servers | keys[] | select(startswith("t3"))' "$POLICY" | sed 's/^\(.*\)$/mcp__\1__/' | sort | tr '\n' ' ')
if [ -n "$guard_prefixes" ] && [ "$guard_prefixes" = "$policy_prefixes" ]; then ok "POL-3 the policy's T3 keys equal the guard's T3_TOOL_PREFIXES"
else bad "POL-3 policy keys ($policy_prefixes) differ from the guard's prefixes ($guard_prefixes)"; fi
# shellcheck disable=SC2016 # the adapter's literal guard join, matched as text
if grep -qF '[ "$srv" = "t3-code" ]' "$REPO/scripts/hooks/antigravity-hook-adapter.sh" \
    && jq -e '.laneMcpServers | index("t3-code") != null' "$REPO/scripts/t3/antigravity-profiles.json" >/dev/null; then
    ok "POL-3 the Antigravity adapter joins the guard on t3-code, and t3-code is a lane server"
else
    bad "POL-3 the Antigravity adapter's t3-code guard join or laneMcpServers entry is missing"
fi

echo "== T3 schedule_task: a bound interval without a fresh session is refused on every registry harness =="
SCHED_BOUND='{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}'
SCHED_DEFAULT='{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000}}'
SCHED_TEXT='{"prompt":"coordinate","schedule":"{\"type\":\"interval\",\"everyMs\":1800000}","bindToCurrentThread":true,"freshSession":false}'
SCHED_FRESH='{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":true}'
SCHED_UNBOUND='{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":false,"freshSession":false}'
for id in $HARNESS_IDS; do
    run_harness "$id" schedule_task "$SCHED_BOUND" deny "SCHED-BOUND denied" "non-fresh-bound-interval"
    run_harness "$id" schedule_task "$SCHED_DEFAULT" deny "SCHED-DEFAULT denied" "non-fresh-bound-interval"
    run_harness "$id" schedule_task "$SCHED_TEXT" deny "SCHED-TEXT denied" "non-fresh-bound-interval"
    run_harness "$id" schedule_task "$SCHED_FRESH" allow "fresh-session interval allowed"
    run_harness "$id" schedule_task "$SCHED_UNBOUND" allow "unbound interval allowed"
done

echo "== T3 preview tools (plugin-profiles previewBrowserTools): no lane guard denies one, so the profile option only adds an allow rule =="
PREVIEW_TOOLS="$(jq -r '.previewBrowserTools[]?' "$REPO/scripts/lanes/plugin-profiles.json")"
if [ -n "$PREVIEW_TOOLS" ]; then ok "the registry lists the preview tools"; else bad "the registry lists no preview tools"; fi
for tool in $PREVIEW_TOOLS; do
    run_claude guard-t3-thread-tools.sh "$tool" "$ARGS_SEND" allow "$tool allowed on claude"
    run_codex "$tool" "$ARGS_SEND" allow "$tool allowed on codex"
    run_antigravity "$tool" "$ARGS_SEND" allow "$tool allowed on antigravity"
done

echo "== T3 maintainer thread, schedule and inherit rules (K1): the same verdict on every registry harness =="
printf '{"providerInstances":{"claudeAgent_maintainer-hooks":{"driver":"claudeAgent","enabled":true,"config":{}},"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{}}}}\n' > "$T3CODE_HOME/userdata/settings.json"
cat > "$TMP/mkdb.py" <<'EOF'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE scheduled_tasks (task_id TEXT PRIMARY KEY, thread_id TEXT, model_selection_json TEXT);
""")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('T-maint','claudeAgent_maintainer-hooks','{}','PT-maint')")
con.execute("INSERT INTO scheduled_tasks VALUES ('S-bound-maint','T-maint',NULL)")
con.commit()
EOF
python3 -I "$TMP/mkdb.py" "$T3CODE_HOME/userdata/statev2.sqlite" || bad "K1: the fixture DB could not be built"
K1_SEND='{"threadId":"T-maint","message":"x"}'
K1_RUN='{"taskId":"S-bound-maint"}'
K1_LAUNCH='{"message":"x"}'
for id in $HARNESS_IDS; do
    run_harness "$id" t3_thread_send "$K1_SEND" deny "K1 G1: a send to a maintainer thread denied" "rule maintainer-thread"
    run_harness "$id" run_scheduled_task_now "$K1_RUN" deny "K1 G17: firing a maintainer schedule denied" "rule maintainer-schedule"
    HIMMEL_MAINTAINER_ACTION=hook-edit run_harness "$id" t3_thread_launch "$K1_LAUNCH" deny "K1 G12: an inheriting launch from a maintainer session denied" "maintainer-inherit (env)"
    run_harness "$id" schedule_task "$SCHED_UNBOUND" allow "K1: an inheriting schedule with no session id and no maintainer env allowed"
done

echo "== T3 tool_call wrapper: the wrapped call gets the direct call's verdict on claude, codex and antigravity =="
wrapt() { jq -cn --arg n "$1" --argjson a "$2" --arg s "${3:-}" 'if $s == "" then {name: $n, arguments: $a} else {name: $n, arguments: $a, toolSummary: $s} end'; }
mkdir -p "$TMP/bin-wp"
cat > "$TMP/bin-wp/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${0%/*}/../gh-wp.log"
if [ "$3" = 77 ]; then echo '{"state":"OPEN"}'; else echo '{"state":"MERGED"}'; fi
EOF
chmod +x "$TMP/bin-wp/gh"
unwatch_side() {
    local h="$1" tool="$2" args="$3" expect="$4" label="$5" num="$6" calls
    : > "$TMP/gh-wp.log"
    PATH="$TMP/bin-wp:$PATH" run_harness "$h" "$tool" "$args" "$expect" "$label" "still open"
    calls=$(cat "$TMP/gh-wp.log")
    if [[ "$calls" == "pr view $num "* && "$calls" != *$'\n'* ]]; then
        ok "$h: $label queried PR $num"
    else
        bad "$h: $label expected PR $num, got '$calls'"
    fi
}
parity() {
    local h="$1" tool="$2" args="$3" expect="$4" label="$5" want="${6:-}" sum="${7:-}" dargs
    dargs="$args"
    [ -z "$sum" ] || dargs="$(jq -c --arg s "$sum" '. + {toolSummary: $s}' <<<"$args")"
    local runner=run_harness
    [ "$tool" != unwatch_pull_request ] || runner=unwatch_side
    "$runner" "$h" "$tool" "$dargs" "$expect" "$label direct" "$want"
    "$runner" "$h" tool_call "$(wrapt "$tool" "$args" "$sum")" "$expect" "$label wrapped" "$want"
}
run_antigravity_lazy() {
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}"
    run_antigravity "$tool" "$args" "$expect" "$label" "$want" \
        ".toolCall.name = \"call_mcp_tool\" | .toolCall.args = {ServerName: \"t3-code\", ToolName: \"$tool\", Arguments: .toolCall.args, toolSummary: \"lazy\"}"
}
WP_UNROUTED='{"title":"Work","message":"go","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"high"}]}}'
WP_ROUTED='{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"claudeAgent","model":"claude-sonnet-5-6","options":[{"id":"effort","value":"medium"}]}}'
WP_DELEGATE='{"task":"do work","target":{"providerInstanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"high"}]}}'
WP_THREADS='{"threads":[{"title":"Work","message":"go","prompt":"unrouted instructions","target":{"providerInstanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}]}'
WP_MERGE='{"pullRequestUrl":"https://github.com/o/r/pull/1"}'
for h in claude codex antigravity; do
    parity "$h" t3_thread_launch "$WP_UNROUTED" deny "WP-1 unrouted launch" "has no route"
    parity "$h" delegate_task "$WP_DELEGATE" deny "WP-2 unrouted delegate_task" "has no route"
    parity "$h" create_threads "$WP_THREADS" deny "WP-3 unrouted create_threads" "has no route"
    parity "$h" t3_thread_launch "$WP_ROUTED" allow "WP-4 routed launch"
    parity "$h" t3_thread_launch "$WP_ROUTED" allow "WP-4t routed launch with toolSummary" "" "launch"
    parity "$h" t3_thread_launch "$ARGS_BYPASS" deny "WP-5 bypass instance" "claudeBypass"
    for pr in pull_request_merge pull_request_create pull_request_review; do
        parity "$h" "$pr" "$WP_MERGE" deny "WP-6 $pr" "t3-pr-route"
    done
    parity "$h" schedule_task "$SCHED_BOUND" deny "WP-7 bound non-fresh schedule" "non-fresh-bound-interval"
    parity "$h" schedule_task "$SCHED_FRESH" allow "WP-7 fresh schedule"
    parity "$h" unwatch_pull_request '{"repository":"o/r","number":77}' deny "WP-8 unwatch open PR" 77
    parity "$h" unwatch_pull_request '{"url":"https://github.com/o/r/pull/77"}' deny "WP-8u explicit URL" 77
    parity "$h" unwatch_pull_request '{"repository":"o/r","number":77,"toolSummary":"https://github.com/o/r/pull/78"}' deny "WP-8c conflicting summaries" 77 "Unwatch PR"
    unwatch_side "$h" tool_call '{"name":"unwatch_pull_request","arguments":{"repository":"o/r","number":77},"note":"https://github.com/o/r/pull/78"}' deny "WP-8n wrapper note" 77
    parity "$h" unwatch_pull_request '{"repository":"o/r","number":78}' allow "WP-8m merged PR" 78
    parity "$h" t3_mcp_server_update '{"servers":{}}' deny "WP-9 t3_mcp_server_update" "mcp-policy: refusing"
    parity "$h" t3_thread_read '{"threadId":"T1"}' allow "WP-10 benign read"
    parity "$h" t3_thread_read '{"threadId":"T1"}' allow "WP-10t benign read with toolSummary" "" "read"
    run_harness "$h" tool_call '{"name":"t3_thread_read"}' allow "WP-10n wrapped read with arguments absent"
    run_harness "$h" tool_call '{"name":"t3_thread_read","arguments":null}' allow "WP-10n wrapped read with arguments null"
    for bad in 'null' '"t3_thread_read"' '{"arguments":{}}' '{"name":7,"arguments":{}}' '{"name":"a b","arguments":{}}' '{"name":"no_such_tool","arguments":{}}' \
        '{"name":"tool_call","arguments":{}}' '{"name":"t3_thread_read","arguments":"x"}' '{"name":"t3_thread_read","arguments":{"_wrapper":{}}}'; do
        run_harness "$h" tool_call "$bad" deny "WP-11 malformed wrapper $bad" "tool_call"
    done
    run_harness "$h" tool_call "$(jq -c '. + {modelSelection: {instanceId: "claudeAgent"}}' <<<"$(wrapt t3_thread_launch "$WP_ROUTED")")" deny "WP-12 wrapper-level sibling on a launch" "keys beside name, arguments and toolSummary"
    run_harness "$h" tool_call "$(jq -c '. + {toolSummary: 7}' <<<"$(wrapt t3_thread_launch "$WP_ROUTED")")" deny "WP-12 numeric toolSummary on a launch" "keys beside name, arguments and toolSummary"
done

WP13_LEDGER="$TMP/wp13-ledger.jsonl"
SAVED_LEDGER="$HIMMEL_ROUTE_LEDGER"
: >"$WP13_LEDGER"
export HIMMEL_ROUTE_LEDGER="$WP13_LEDGER" ROUTE_GUARD_OK=1
for h in claude codex; do parity "$h" t3_thread_launch "$WP_UNROUTED" allow "WP-13 ROUTE_GUARD_OK lifts an unrouted launch"; done
parity antigravity t3_thread_launch "$WP_UNROUTED" deny "WP-13 ROUTE_GUARD_OK is scrubbed by the adapter" "has no route"
unset ROUTE_GUARD_OK
export HIMMEL_ROUTE_LEDGER="$SAVED_LEDGER"
if [ "$(jq -c 'select(.outcome == "bypass" and (.tool | endswith("__t3_thread_launch")))' "$WP13_LEDGER" | wc -l | tr -d ' ')" = 4 ]; then
    ok "WP-13 claude and codex each record a bypass row for the direct and the wrapped launch"
else
    bad "WP-13 bypass rows: $(jq -c '[.outcome, .tool]' "$WP13_LEDGER" | tr '\n' ' ')"
fi

run_antigravity_lazy tool_call "$(wrapt t3_thread_launch "$WP_UNROUTED")" deny "WP-A1 lazy call_mcp_tool around a wrapped unrouted launch" "has no route"
run_antigravity_lazy tool_call "$(wrapt unwatch_pull_request "$ARGS_UNWATCH_OPEN")" deny "WP-A2 lazy call_mcp_tool around a wrapped unwatch of an open PR" "still open"
run_antigravity_lazy t3_thread_launch "$WP_UNROUTED" deny "WP-A3 lazy call_mcp_tool around a direct unrouted launch" "has no route"

run_codex tool_call "$(wrapt t3_thread_launch "$WP_UNROUTED")" deny "WP-C1 direct-server prefix, wrapped unrouted launch" "has no route" mcp__t3_code_direct__
run_codex tool_call "$(wrapt unwatch_pull_request "$ARGS_UNWATCH_OPEN")" deny "WP-C1 direct-server prefix, wrapped unwatch of an open PR" "still open" mcp__t3_code_direct__
WP_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command' "$REPO/.codex/hooks.json")"
WP_CHAIN_OK=1
for g in mcp-policy.sh guard-t3-thread-tools.sh guard-t3-route.sh block-t3code-unwatch-open-pr.sh; do
    case "$WP_CHAIN" in *"$g"*) ;; *) WP_CHAIN_OK=0 ;; esac
done
WP_RE="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .matcher' "$REPO/.codex/hooks.json")"
for tn in mcp__t3-code__tool_call mcp__t3_code__tool_call mcp__t3_code_direct__tool_call; do
    TN="$tn" RE="$WP_RE" node -e 'process.exit(new RegExp("^(?:" + process.env.RE + ")$").test(process.env.TN) ? 0 : 1)' || WP_CHAIN_OK=0
done
if [ "$WP_CHAIN_OK" = 1 ]; then ok "WP-C2 the codex mcp chain names the four guards and matches the three tool_call spellings"; else bad "WP-C2 the codex mcp chain lacks a guard or a tool_call spelling"; fi

WP_CLAUDE_CMDS="$(claude_cmds_for_tool mcp__t3-code__tool_call)"
WP_S1_MISSING=""
for g in guard-t3-thread-tools.sh guard-t3-route.sh block-t3code-unwatch-open-pr.sh mcp-policy.sh; do
    case "$WP_CLAUDE_CMDS" in *"$g"*) ;; *) WP_S1_MISSING="$WP_S1_MISSING $g" ;; esac
done
if [ -z "$WP_S1_MISSING" ]; then ok "WP-S1 the claude matchers send mcp__t3-code__tool_call to all four guards"; else bad "WP-S1 claude matchers miss:$WP_S1_MISSING"; fi

WP_LIB="$REPO/scripts/hooks/lib/t3-tool-call.sh"
WP_S2_MISSING=""
WP_KNOWN="$(sed -n 's/^T3_KNOWN_TOOLS="\(.*\)"$/\1/p' "$WP_LIB" 2>/dev/null)"
for k in $(jq -r '.servers["t3-code"].tools | keys[]' "$POLICY"); do
    case " $WP_KNOWN " in *" $k "*) ;; *) WP_S2_MISSING="$WP_S2_MISSING $k" ;; esac
done
if [ -n "$WP_KNOWN" ] && [ -z "$WP_S2_MISSING" ]; then ok "WP-S2 every policy-classified t3-code tool is in T3_KNOWN_TOOLS"; else bad "WP-S2 T3_KNOWN_TOOLS misses:${WP_S2_MISSING:- (lib unreadable)}"; fi

WP_S3="$(REPO="$REPO" node -e '
const h = require(process.env.REPO + "/scripts/hooks/hook-integrity.js");
let bad = [];
for (const g of ["guard-t3-thread-tools.sh", "guard-t3-route.sh", "block-t3code-unwatch-open-pr.sh"]) {
  const f = process.env.REPO + "/scripts/hooks/" + g;
  const c = h.sourcedClosure(f, process.env.REPO);
  if (!c.libs.includes(process.env.REPO + "/scripts/hooks/lib/t3-tool-call.sh") || c.unresolved.length) bad.push(g);
}
console.log(bad.join(" "));
' 2>&1)"
if [ -z "$WP_S3" ]; then ok "WP-S3 each guard's source closure lists the tool_call lib with nothing unresolved"; else bad "WP-S3 closure problem: $WP_S3"; fi


printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
