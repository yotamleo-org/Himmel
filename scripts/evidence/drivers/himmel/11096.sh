#!/usr/bin/env bash
# evidence: The Antigravity adapter refuses a token-shaped web search, a busy loop and a delegated brief with no RETASK block or a used one, and lets ordinary calls through.
# verify: feature
# mutate: scripts/hooks/antigravity-hook-adapter.sh::block-busy-loop.sh \
# not-shown: a live Antigravity thread, which the sandbox has no model or T3 Code to run
# not-shown: that a real Antigravity reports a finished delegation in the payload shape used here
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
command -v node >/dev/null 2>&1 || fail "node is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-11096.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

unset HIMMEL_WORKER HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_SESSION_CLASS HANDOVER_DIR
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
: >"$w/bad"

mine="$w/himmel"
wt="$w/worktree"
mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
cp -R scripts marketplace "$mine/" || fail "fixture copy of the checkout"
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n' >"$mine/.claude/settings.json"
{ git init -q -b main "$mine" && git -C "$mine" add .claude && git -C "$mine" commit -q -m init; } || fail "fixture repo"
git -C "$mine" worktree add -q -b feat/work "$wt" || fail "fixture worktree"

export HOME="$w/user"
export T3CODE_HOME="$w/t3"
mkdir -p "$T3CODE_HOME/userdata" || fail "fixture settings folder"
printf '{"providerInstances":{}}\n' >"$T3CODE_HOME/userdata/settings.json"
export HIMMEL_HOOK_INTEGRITY_DIR="$w/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$w/baseline"
export RUN_HOOK_CHAIN_RUN_LOG="$w/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$w/skips.jsonl"
export HIMMEL_ANTIGRAVITY_PROJECT_DIR="$mine" BUSY_LOOP_LOG="$w/busy.jsonl"
export HIMMEL_ROUTE_LEDGER="$w/routes.jsonl"
export HIMMEL_ROUTE_CLASS="himmel-code"

send() {
    jq -cn --arg e "$1" --arg t "$2" --argjson a "$3" --arg cwd "$wt" \
        '{hookEventName:$e,conversationId:"ev",cwd:$cwd,toolCall:{id:("c-" + $e),name:$t,args:$a}}' |
        bash "$mine/scripts/hooks/antigravity-hook-adapter.sh" 2>"$w/err"
}

ask() {
    local want="$1" mark="$2" label="$3" out="" dec="" why="" got=allow
    out="$(send PreToolUse "$4" "$5")" || got=error
    if [ -n "$out" ]; then
        dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)"
        why="$(printf '%s' "$out" | jq -r '.reason // empty' 2>/dev/null)"
        if [ "$got" = allow ] && [ "$dec" = deny ]; then got=deny; else got=error; fi
    fi
    if [ "$got" = deny ]; then
        case "$why" in *"$mark"*) ;; *) got="deny by another check" ;; esac
    fi
    echo "$label -> $got (expected $want)"
    [ "$got" = "$want" ] || echo " [$label]" >>"$w/bad"
}
cmd() { jq -cn --arg c "$1" '{CommandLine:$c}'; }
query() { jq -cn --arg q "$1" '{query:$q}'; }
brief() { jq -cn --arg t "$1" '{task:$t,role:"design",target:{providerInstanceId:"antigravity",model:"gemini-4-neon",options:[{id:"thought_level",value:"high"}]}}'; }

fake="ghp_$(printf 'a%.0s' {1..36})"
nonce="R-0a1b2c3d4e5f"
head="$(printf 'ROUTE: design\nREASON: a fixture brief')"
good="$(printf '%s\nRETASK CHANNEL: %s' "$head" "$nonce")"

echo "ordinary work"
ask allow - "an ordinary command" run_command "$(cmd 'git status')"
ask allow - "a loop that sleeps" run_command "$(cmd 'while true; do sleep 1; done')"
ask allow - "an ordinary search" search_web "$(query 'how long is a token')"

echo "the three refusals"
ask deny block-token-shaped-web-query "a search holding a token shape" search_web "$(query "what is $fake")"
ask deny "busy-loop guard" "a loop that never sleeps" run_command "$(cmd 'while true; do :; done')"
ask deny "no RETASK block" "a brief without the block" mcp_t3-code_delegate_task "$(brief "$head")"
ask allow - "a brief with a fresh nonce" mcp_t3-code_delegate_task "$(brief "$good")"
send PostToolUse mcp_t3-code_delegate_task "$(brief "$good")" >/dev/null
ask deny "already used" "the same nonce after the delegation ran" mcp_t3-code_delegate_task "$(brief "$good")"

bad="$(tr -d '\n' <"$w/bad")"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
