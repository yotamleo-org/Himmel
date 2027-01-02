#!/usr/bin/env bash
# billed-exempt: hermetic hook-probe driver; feeds literal hook JSON to guard scripts and never starts claude, codex or a model
# evidence: A T3 tool called through the tool_call wrapper gets the same answer as the direct call through the Claude, Codex and Antigravity hook paths: a change of the tool servers is refused by the same rule, a read is allowed.
# not-shown: a live T3 session in any harness; the Claude runner wrapper (run-hook-with-bash.js), which needs a pinned session; Grok and Cursor.
# mutate: scripts/hooks/mcp-policy.sh::and $p0.tool == "tool_call"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'tool_call wrapper fixture setup failed' >&2; exit 2; }

command -v jq >/dev/null 2>&1 || setup_error
command -v node >/dev/null 2>&1 || setup_error
repo=$(pwd -P)
[[ -f .claude/settings.json && -f .codex/hooks.json && -f scripts/hooks/antigravity-hook-adapter.sh ]] || setup_error

work=$(mktemp -d "${TMPDIR:?}/ev-12413.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" || setup_error
clean() {
    env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work" \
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
            out=$(printf '%s' "$payload" | clean bash .codex/run-hook.sh --sandbox chain:before 2>&1)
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

wrap() { jq -cn --arg n "$1" --argjson a "$2" '{name: $n, arguments: $a}'; }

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

READ='{"threadId":"T1"}'

check_side() {
    local label="$1" h="$2" side="$3" tool="$4" args="$5" expect="$6" word="$7"
    check "$label" "$(verdict "$h" "$tool" "$args")" "$expect" "$word" "$h" "$side"
}

row() {
    local label="$1" tool="$2" args="$3" expect="$4" word="$5" h
    for h in claude codex antigravity; do
        check_side "$label" "$h" direct "$tool" "$args" "$expect" "$word"
        check_side "$label" "$h" wrapped tool_call "$(wrap "$tool" "$args")" "$expect" "$word"
    done
}

row servers t3_mcp_server_update '{"servers":{}}' deny 'mcp-policy: refusing'
check servers "$(lazy_verdict tool_call "$(wrap t3_mcp_server_update '{"servers":{}}')")" deny 'mcp-policy: refusing' antigravity lazy
row read t3_thread_read "$READ" allow -
echo 'EVIDENCE-CLAIM holds'
