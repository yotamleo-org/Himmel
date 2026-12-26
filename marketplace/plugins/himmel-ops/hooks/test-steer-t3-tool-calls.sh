#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_DIR="$(cd "$HERE/.." && pwd)"
FAILED=0

TMP="$(mktemp -d "${TMPDIR:-/tmp}/steer-t3.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

matcher=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("steer-t3-tool-calls.sh"))) | .matcher' "$PLUGIN_DIR/hooks/hooks.json")
plugin_cmd=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("steer-t3-tool-calls.sh"))) | .hooks[].command' "$PLUGIN_DIR/hooks/hooks.json")

STUB="$TMP/t3"
cat >"$STUB" <<'EOF'
#!/bin/sh
echo start >>"$STUB_DIR/starts"
echo '[{"threadId":"t-idle","title":"idle one","status":"idle","settled":false}]'
EOF
chmod +x "$STUB"

wait_payload() {
    jq -n --argjson ids "$1" '{session_id:"s-steer",hook_event_name:"PreToolUse",cwd:"/",tool_name:"mcp__t3-code__t3_background_wait",tool_input:{taskIds:$ids}}'
}
send_payload() {
    jq -n --arg id "$1" --arg m "$2" '{session_id:"s-steer",hook_event_name:"PreToolUse",cwd:"/",tool_name:"mcp__t3-code__t3_thread_send",tool_input:{threadId:$id,message:"hi",mode:$m}}'
}

run_case() {
    ERR=$(printf '%s' "$1" | env CLAUDE_PLUGIN_ROOT="$PLUGIN_DIR" CLAUDE_PROJECT_DIR="$PLUGIN_DIR" \
        STUB_DIR="$TMP" T3_STEER_BYPASS=0 T3_STEER_BIN="$STUB" T3_STEER_PROJECT="$TMP" ${2:+"$2"} \
        sh -c "${plugin_cmd:-exit 0}" 2>&1 >/dev/null)
    RC=$?
}

assert_eq() {
    if [ "$3" = "$2" ]; then echo "PASS $1 ($3)"; else echo "FAIL $1 - expected $2, got $3"; FAILED=$((FAILED + 1)); fi
}
assert_contains() {
    case "$3" in
        *"$2"*) echo "PASS $1" ;;
        *) echo "FAIL $1 - did not contain: $2"; echo "  got: $3"; FAILED=$((FAILED + 1)) ;;
    esac
}
allowed() { assert_eq "$1: exit 0" 0 "$RC"; if [ -z "$ERR" ]; then echo "PASS $1: no text"; else echo "FAIL $1: expected no text, got: $ERR"; FAILED=$((FAILED + 1)); fi; }
refused() { assert_eq "$1: refused (exit 2)" 2 "$RC"; assert_contains "$1: names the right call" "$2" "$ERR"; }

assert_eq "wired: one PreToolUse command" 1 "$(printf '%s' "$plugin_cmd" | grep -c steer-t3-tool-calls.sh)"
assert_eq "wired: only for the wait" mcp__t3-code__t3_background_wait "$matcher"

run_case "$(wait_payload '["b001oqmbs"]')"
allowed "a background Bash id passes"

run_case "$(wait_payload '["b001oqmbs","b0304abax"]')"
allowed "two running ids pass"

run_case "$(wait_payload '["a839ea3b49cc59393"]')"
refused "an Agent id" "its result arrives as a message"
assert_contains "an Agent id: quotes the id" '"a839ea3b49cc59393"' "$ERR"

run_case "$(wait_payload '["PLACEHOLDER"]')"
refused "a PLACEHOLDER" "run_in_background"

run_case "$(wait_payload '["b001oqmbs","a839ea3b49cc59393"]')"
refused "one good id beside an Agent id" "its result arrives as a message"

run_case "$(wait_payload '[""]')"
refused "an empty id" "run_in_background"

run_case "$(wait_payload '[12]')"
refused "a non-string id" "run_in_background"

run_case "$(jq -n '{tool_name:"mcp__t3-code__t3_background_wait",tool_input:{}}')"
allowed "no taskIds: the tool's own error stands"

run_case "$(send_payload t-idle steer)"
allowed "steer on an idle thread passes, T3 starts a turn there"
if [ -e "$TMP/starts" ]; then echo "FAIL a send starts no t3 command"; FAILED=$((FAILED + 1)); else echo "PASS a send starts no t3 command"; fi

run_case "$(wait_payload '["thread:delegated-task:abc123"]')"
allowed "an id of a form the hook does not know passes (fail open)"

run_case "$(wait_payload '["task-PLACEHOLDER-1"]')"
refused "a placeholder inside a longer string" "run_in_background"

run_case "$(wait_payload '["a839ea3b49cc59393\n"]')"
refused "an Agent id with a trailing newline" "its result arrives as a message"

run_case "$(wait_payload '["a839ea3b49cc59393"]')" "T3_STEER_BYPASS=1"
allowed "T3_STEER_BYPASS=1 passes a refused wait"

run_case 'not json at all'
allowed "garbage input passes (fail open)"

run_case "$(jq -n '{tool_name:"mcp__t3-code__t3_thread_list",tool_input:{}}')"
allowed "another T3 tool passes"

if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "$FAILED FAILED"; exit 1; fi
