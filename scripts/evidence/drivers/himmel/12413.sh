#!/usr/bin/env bash
# billed-exempt: hermetic hook-probe driver; feeds literal hook JSON to guard scripts and never starts claude, codex or a model
# evidence: A T3 tool called through the tool_call wrapper gets the same allow or deny, with the same rule, as the direct call through the Claude, Codex and Antigravity hook paths, and an unreadable wrapper is refused.
# not-shown: a live T3 session in any harness; the Claude runner wrapper (run-hook-with-bash.js), which needs a pinned session; Grok and Cursor; the plugin-lane retask nudge.
# mutate: scripts/hooks/guard-t3-route.sh:86
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'tool_call wrapper fixture setup failed' >&2; exit 2; }

command -v jq >/dev/null 2>&1 || setup_error
command -v node >/dev/null 2>&1 || setup_error
repo=$(pwd -P)
route_class=himmel-code
[[ -f .claude/settings.json && -f .codex/hooks.json && -f scripts/hooks/antigravity-hook-adapter.sh ]] || setup_error

work=$(mktemp -d "${TMPDIR:?}/ev-12413.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/home" "$work/t3home/userdata" || setup_error
printf '{"providerInstances":{"claudeBypass":{"driver":"claudeAgent","environment":[{"name":"AGENTS_MD_OK","value":"1"}]}}}\n' > "$work/t3home/userdata/settings.json" || setup_error
printf '#!/bin/sh\nprintf %s\n' "'{\"state\":\"OPEN\",\"mergeStateStatus\":\"BLOCKED\",\"reviewDecision\":\"\"}'" > "$work/bin/gh" || setup_error
chmod +x "$work/bin/gh" || setup_error

clean() {
    env -i PATH="$work/bin:$PATH" HOME="$work/home" TMPDIR="$work" T3CODE_HOME="$work/t3home" \
        HIMMEL_ROUTE_LEDGER="$work/route.jsonl" \
        HIMMEL_ROUTE_CLASS="$route_class" \
        MCP_POLICY_AUDIT_LOG="$work/audit.jsonl" \
        HIMMEL_GUARD_REFUSALS_LOG="$work/refusals.jsonl" \
        HIMMEL_ANTIGRAVITY_PROJECT_DIR="$repo" \
        CLAUDE_PROJECT_DIR="$repo" "$@"
}

claude_scripts() {
    TOOL_NAME="$1" node -e '
const h = JSON.parse(require("fs").readFileSync(".claude/settings.json", "utf8")).hooks || {};
const seen = [];
for (const b of h.PreToolUse || []) {
  const m = String(b.matcher || "");
  if (!m || m === ".*" || m === "*" || !new RegExp("^(?:" + m + ")$").test(process.env.TOOL_NAME)) continue;
  for (const e of b.hooks || []) {
    const c = String(e.command || "").split("; else ")[0];
    for (const s of c.match(/scripts\/hooks\/[A-Za-z0-9_.-]+\.sh/g) || []) if (!seen.includes(s)) seen.push(s);
  }
}
console.log(seen.join("\n"));
'
}

codex_chain=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command' .codex/hooks.json | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p' | head -n 1)
[[ -n $codex_chain ]] || setup_error

agy_verdict() {
    local out
    out=$(printf '%s' "$1" | clean bash scripts/hooks/antigravity-hook-adapter.sh --event PreToolUse 2>/dev/null)
    [[ $(jq -r '.decision // empty' <<<"$out" 2>/dev/null) == deny ]] && { printf 'deny:%s' "$out"; return; }
    printf allow
}

verdict() {
    local h="$1" tool="$2" args="$3" payload out rc=0 s
    case "$h" in
        claude)
            payload=$(jq -cn --arg t "mcp__t3-code__$tool" --argjson a "$args" --arg cwd "$work" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:$cwd}') || setup_error
            while IFS= read -r s; do
                [[ -n $s ]] || continue
                out=$(printf '%s' "$payload" | clean bash "$s" 2>&1); rc=$?
                [[ $rc == 0 ]] || break
            done < <(claude_scripts "mcp__t3-code__$tool")
            [[ $rc == 2 ]] && { printf 'deny:%s' "$out"; return; }
            printf allow ;;
        codex)
            payload=$(jq -cn --arg t "mcp__t3_code__$tool" --argjson a "$args" --arg cwd "$work" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:$cwd}') || setup_error
            out=$(printf '%s' "$payload" | clean bash .codex/run-hook.sh "$codex_chain" 2>&1)
            [[ $(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$out" 2>/dev/null) == deny ]] && { printf 'deny:%s' "$out"; return; }
            printf allow ;;
        antigravity)
            payload=$(jq -cn --arg t "mcp_t3-code_$tool" --argjson a "$args" --arg cwd "$work" --arg ws "$repo" \
                '{hookEventName:"PreToolUse",conversationId:"ev-1",cwd:$cwd,workspacePaths:[$ws],toolCall:{id:"c1",name:$t,args:$a}}') || setup_error
            agy_verdict "$payload" ;;
    esac
}

lazy_verdict() {
    agy_verdict "$(jq -cn --arg t "$1" --argjson a "$2" --arg cwd "$work" --arg ws "$repo" \
        '{hookEventName:"PreToolUse",conversationId:"ev-1",cwd:$cwd,workspacePaths:[$ws],toolCall:{id:"c1",name:"call_mcp_tool",args:{ServerName:"t3-code",ToolName:$t,Arguments:$a,toolSummary:"lazy"}}}')" || setup_error
}

wrap() { jq -cn --arg n "$1" --argjson a "$2" --arg s "${3:-}" 'if $s == "" then {name: $n, arguments: $a} else {name: $n, arguments: $a, toolSummary: $s} end'; }

check() {
    local label="$1" got="$2" expect="$3" word="$4" h="$5" side="$6"
    if [[ $expect == allow ]]; then
        [[ $got == allow ]] || fail "$side $label denied on $h"
        echo "$h $label $side: allow"
        return 0
    fi
    [[ $got != allow ]] || fail "$side $label allowed on $h"
    [[ $got == *"$word"* ]] || fail "$side $label rule-missing on $h"
    echo "$h $label $side: deny, rule ok"
}

UNROUTED='{"title":"Work","message":"go","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"high"}]}}'
ROUTED='{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"claudeAgent","model":"claude-sonnet-5-5","options":[{"id":"effort","value":"medium"}]}}'
DELEGATE='{"task":"do work","target":{"providerInstanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"high"}]}}'
BYPASS='{"title":"Work","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}'
UNWATCH='{"url":"https://github.com/o/r/pull/123"}'
MERGE='{"pullRequestUrl":"https://github.com/o/r/pull/1"}'
READ='{"threadId":"T1"}'

row() {
    local label="$1" tool="$2" args="$3" expect="$4" word="$5" sum="${6:-}" h dargs sarg
    for h in claude codex antigravity; do
        dargs="$args"; sarg=""
        if [[ $h == antigravity && -n $sum ]]; then dargs=$(jq -c --arg s "$sum" '. + {toolSummary: $s}' <<<"$args"); sarg="$sum"; fi
        check "$label" "$(verdict "$h" "$tool" "$dargs")" "$expect" "$word" "$h" direct
        check "$label" "$(verdict "$h" tool_call "$(wrap "$tool" "$args" "$sarg")")" "$expect" "$word" "$h" wrapped
    done
}

row WP-1 t3_thread_launch "$UNROUTED" deny 'has no route'
row WP-2 delegate_task "$DELEGATE" deny 'has no route'
row WP-8 unwatch_pull_request "$UNWATCH" deny 'still open'
row WP-9 t3_mcp_server_update '{"servers":{}}' deny 'mcp-policy: refusing'
row WP-5 t3_thread_launch "$BYPASS" deny 'claudeBypass'
row WP-6 pull_request_merge "$MERGE" deny 't3-pr-route'
for h in claude codex antigravity; do
    check WP-11 "$(verdict "$h" tool_call '{"name":7}')" deny tool_call "$h" wrapped
done
check WP-A1 "$(lazy_verdict tool_call "$(wrap t3_thread_launch "$UNROUTED")")" deny 'has no route' antigravity wrapped
row WP-4 t3_thread_launch "$ROUTED" allow - launch
row WP-10 t3_thread_read "$READ" allow - read
echo 'EVIDENCE-CLAIM holds'
