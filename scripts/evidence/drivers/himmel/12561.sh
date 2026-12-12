#!/usr/bin/env bash
# evidence: the plugin's x.com WebFetch redirect fires in himmel scope only; a plain repo outside himmel is no longer denied
# not-shown: the other 33 gated plugin entries, the Codex adapter, and a live Claude Code session
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-12561.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

command -v jq >/dev/null 2>&1 || fail "jq is missing"
plugin="$PWD/marketplace"
plugin="$plugin/plugins/himmel-ops"
walled="redirect-webfetch"
cmd="$(jq -r --arg n "$walled" '.hooks.PreToolUse[].hooks[].command | select(contains($n + "-walled-hosts.sh"))' "$plugin/hooks/hooks.json")"
[ -n "$cmd" ] || fail "the plugin wires no walled-host redirect"

cfg="$w/cfg"
cache="$cfg"
for d in plugins cache himmel himmel-ops 0.0.0; do cache="$cache/$d"; done
mkdir -p "$cache" "$w/primary" "$w/other" || fail "fixture folders"
cp -R "$plugin/hooks" "$cache/hooks" || fail "fixture plugin copy"
git init -q "$w/primary" || fail "fixture primary repo"
git init -q "$w/other" || fail "fixture plain repo"

payload='{"session_id":"s-ev","tool_name":"WebFetch","tool_input":{"url":"https://x.com/a/status/1","prompt":"p"}}'

run_hook() {
    local out
    out="$(cd "$1" && printf '%s' "$payload" | env -u WALLED_TOOLING_DIR HOME="$w" CLAUDE_CONFIG_DIR="$cfg" \
        CLAUDE_PLUGIN_ROOT="$cache" CLAUDE_PROJECT_DIR="$1" HIMMEL_REPO="$w/primary" WEBFETCH_WALLED_LOG="$w/deny.jsonl" \
        HIMMEL_WEBFETCH_WALLED_OK=0 sh -c "$cmd" 2>"$w/err")"
    rc=$?
    decision="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null)" || decision=unreadable
}

echo "control: WebFetch of an x.com post from inside the himmel primary checkout"
run_hook "$w/primary"
echo "hook exit code: $rc, decision: ${decision:-none}"
[ "$rc" -eq 2 ] && [ "$decision" = deny ] || fail "the control did not deny in himmel scope (exit $rc, decision ${decision:-none})"

echo "WebFetch of an x.com post from a plain repo that is not the himmel primary checkout"
run_hook "$w/other"
echo "hook exit code: $rc, decision: ${decision:-none}"
[ "$rc" -eq 0 ] || fail "the hook exited $rc for a repo outside himmel (decision ${decision:-none})"
[ "$decision" != deny ] || fail "the hook denied a repo outside himmel"
echo "EVIDENCE-CLAIM holds"
exit 0
