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
export T3CODE_HOME="$TMP/t3home"
mkdir -p "$HOME/.himmel" "$T3CODE_HOME/userdata"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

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
    local args="$2" expect="$3" label="$4" want="${5:-}" raw_tool="mcp_t3-code_$1"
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
    }')"
    out="$(printf '%s' "$payload" | bash "$REPO/$AGY_ADAPTER_REL" --event PreToolUse 2>"$TMP/agy.err")"; rc=$?
    if [ "$expect" = "deny" ]; then
        dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null || true)"
        if [ "$rc" -eq 0 ] && [ "$dec" = "deny" ] && grep -qF -- "$want" <<<"$out"; then ok "antigravity: $label"; else bad "antigravity: $label (rc=$rc out=$out err=$(cat "$TMP/agy.err"))"; fi
    else
        if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "antigravity: $label"; else bad "antigravity: $label (rc=$rc out=$out err=$(cat "$TMP/agy.err"))"; fi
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
      if (!c || c.includes("session-run-hook.ts")) continue;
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
    local tool="$1" args="$2" expect="$3" label="$4" want="${5:-}"
    local full_tool="mcp__t3-code__$tool"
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
        '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:$cwd}')"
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
    esac
}

HARNESS_IDS="claude codex antigravity"
ARGS_SEND='{"threadId":"thread-1","message":"hello"}'

HW_MISSING=""
for t in Agent mcp__t3-code__t3_thread_launch mcp__t3-code__create_threads mcp__t3-code__delegate_task; do
    grep -E '^disallowedTools:' "$REPO/.claude/agents/haiku-worker.md" | grep -E "(^|[ ,:])$t([ ,]|$)" >/dev/null || HW_MISSING="$HW_MISSING $t"
done
if [ -z "$HW_MISSING" ]; then
    ok "claude: haiku-worker.md disallows Agent and all three T3 launch tools"
else
    bad "claude: haiku-worker.md disallowedTools is missing:$HW_MISSING"
fi

echo "== T3 tool parity: every tool is allowed on every wired harness =="
for tool in t3_thread_send t3_thread_transfer t3_thread_search t3_thread_list t3_thread_read \
            t3_environment_read t3_project_list t3_project_read pull_request_read \
            ci_logs ci_rerun read_issue create_issue preview_open schedule_task \
            send_to_user html_preview html_render; do
    for id in $HARNESS_IDS; do
        run_harness "$id" "$tool" "$ARGS_SEND" allow "$tool benign call allowed"
    done
done

echo "== T3 tools in the policy: a refused one is refused, no started check refuses another one =="
POLICY="$REPO/scripts/guardrails/mcp-policy.json"
run_claude_chain t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
run_codex t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
run_codex t3_mcp_server_update '{}' deny "PRF direct-server MCP server update refused by policy" 'mcp-policy: refusing' mcp__t3_code_direct__
run_antigravity t3_mcp_server_update '{}' deny "PRF MCP server update refused by policy" 'mcp-policy: refusing'
echo "PRF ran: t3_mcp_server_update (policy refusal rows)"
run_claude_chain t3_project_delete '{}' deny "PRF T3 project delete refused by policy" 'mcp-policy: refusing'
run_codex t3_project_delete '{}' deny "PRF T3 project delete refused by policy" 'mcp-policy: refusing'
run_codex t3_project_delete '{}' deny "PRF direct-server T3 project delete refused by policy" 'mcp-policy: refusing' mcp__t3_code_direct__
run_antigravity t3_project_delete '{}' deny "PRF T3 project delete refused by policy" 'mcp-policy: refusing'
echo "PRF ran: t3_project_delete (policy refusal rows)"

for tool in $(jq -r '.servers["t3-code"].tools | keys[]' "$POLICY"); do
    case "$tool" in t3_mcp_server_update | t3_project_delete) continue ;; esac
    for id in $HARNESS_IDS; do
        run_harness "$id" "$tool" '{"number":7}' allow "PRF $tool allowed"
    done
    echo "PRF ran: $tool"
done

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
if jq -e '.laneMcpServers | index("t3-code") != null' "$REPO/scripts/t3/antigravity-profiles.json" >/dev/null; then
    ok "POL-3 t3-code is a lane server of Antigravity"
else
    bad "POL-3 t3-code is missing in laneMcpServers"
fi

echo "== T3 preview tools (plugin-profiles previewBrowserTools): no wired check denies one, so the profile option only adds an allow rule =="
PREVIEW_TOOLS="$(jq -r '.previewBrowserTools[]?' "$REPO/scripts/lanes/plugin-profiles.json")"
if [ -n "$PREVIEW_TOOLS" ]; then ok "the registry lists the preview tools"; else bad "the registry lists no preview tools"; fi
for tool in $PREVIEW_TOOLS; do
    run_claude_chain "$tool" "$ARGS_SEND" allow "$tool allowed on claude"
    run_codex "$tool" "$ARGS_SEND" allow "$tool allowed on codex"
    run_antigravity "$tool" "$ARGS_SEND" allow "$tool allowed on antigravity"
done

echo "== T3 tool_call wrapper: the wrapped call gets the direct call's verdict on claude, codex and antigravity =="
wrapt() { jq -cn --arg n "$1" --argjson a "$2" --arg s "${3:-}" 'if $s == "" then {name: $n, arguments: $a} else {name: $n, arguments: $a, toolSummary: $s} end'; }
parity() {
    local h="$1" tool="$2" args="$3" expect="$4" label="$5" want="${6:-}" sum="${7:-}" dargs
    dargs="$args"
    [ -z "$sum" ] || dargs="$(jq -c --arg s "$sum" '. + {toolSummary: $s}' <<<"$args")"
    run_harness "$h" "$tool" "$dargs" "$expect" "$label direct" "$want"
    run_harness "$h" tool_call "$(wrapt "$tool" "$args" "$sum")" "$expect" "$label wrapped" "$want"
}
WP_ROUTED='{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"claudeAgent","model":"claude-sonnet-5-6","options":[{"id":"effort","value":"medium"}]}}'
for h in $HARNESS_IDS; do
    parity "$h" t3_thread_launch "$WP_ROUTED" allow "WP-4 routed launch"
    parity "$h" t3_thread_launch "$WP_ROUTED" allow "WP-4t routed launch with toolSummary" "" "launch"
    parity "$h" t3_mcp_server_update '{"servers":{}}' deny "WP-9 t3_mcp_server_update" "mcp-policy: refusing"
    parity "$h" t3_thread_read '{"threadId":"T1"}' allow "WP-10 benign read"
    parity "$h" t3_thread_read '{"threadId":"T1"}' allow "WP-10t benign read with toolSummary" "" "read"
    run_harness "$h" tool_call '{"name":"t3_thread_read"}' allow "WP-10n wrapped read with arguments absent"
    run_harness "$h" tool_call '{"name":"t3_thread_read","arguments":null}' allow "WP-10n wrapped read with arguments null"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
