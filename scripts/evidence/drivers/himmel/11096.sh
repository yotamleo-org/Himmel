#!/usr/bin/env bash
# evidence: The Antigravity adapter refuses one call for each of eight checks, a token-shaped web search, a busy loop and a delegated brief with no RETASK block or a used one, the Codex shell entry refuses what the Claude side refuses, and all still let ordinary work through.
# verify: feature
# mutate: scripts/hooks/antigravity-hook-adapter.sh::block-busy-loop.sh \
# not-shown: a live Antigravity thread, which the sandbox has no model or T3 Code to run
# not-shown: that a real Antigravity reports a finished delegation in the payload shape used here
# not-shown: that a real Codex loads the shell entry and asks its user to approve it; only a real Codex shows the loading
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
command -v node >/dev/null 2>&1 || fail "node is not on PATH"
command -v python3 >/dev/null 2>&1 || fail "python3 is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-11096.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

unset HIMMEL_WORKER HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_SIGNER HIMMEL_RELEASE_MANAGER HIMMEL_SESSION_CLASS HANDOVER_DIR
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
: >"$w/bad"

at() {
    export HOME="$1/user"
    export HIMMEL_HOOK_INTEGRITY_DIR="$1/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$1/baseline"
    export RUN_HOOK_CHAIN_RUN_LOG="$1/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$1/skips.jsonl"
}

antigravity() {
    local w="$w/agy"
    local mine="$w/himmel" wt="$w/worktree"
    mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
    cp -R scripts marketplace "$mine/" || fail "fixture copy of the checkout"
    printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n' >"$mine/.claude/settings.json"
    { git init -q -b main "$mine" && git -C "$mine" add .claude && git -C "$mine" commit -q -m init; } || fail "fixture repo"
    git -C "$mine" worktree add -q -b feat/work "$wt" || fail "fixture worktree"

    at "$w"
    export HIMMEL_ANTIGRAVITY_PROJECT_DIR="$mine"

    ask() {
        local want="$1" mark="$2" label="$3" tool="$4" args="$5" payload="" out="" dec="" why="" got=allow
        shift 5
        payload="$(jq -cn --arg t "$tool" --argjson a "$args" --arg cwd "$wt" '{hookEventName:"PreToolUse",conversationId:"ev",cwd:$cwd,toolCall:{id:"c1",name:$t,args:$a}}')"
        out="$(printf '%s' "$payload" | env "$@" bash "$mine/scripts/hooks/antigravity-hook-adapter.sh" 2>"$w/err")" || got=error
        if [ -n "$out" ]; then
            dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)"
            why="$(printf '%s' "$out" | jq -r '.reason // empty' 2>/dev/null)"
            if [ "$got" = allow ] && [ "$dec" = deny ]; then got=deny; else got=error; fi
        fi
        if [ "$got" = deny ]; then
            case "$why" in *"$mark"*) ;; *) got="deny by another check" ;; esac
        fi
        echo "$label -> $got (expected $want)"
        [ "$got" = "$want" ] || echo " [$label]" >>"$w/../bad"
    }
    cmd() { jq -cn --arg c "$1" '{CommandLine:$c}'; }
    file() { jq -cn --arg p "$1" '{Path:$p,Target:"ok",Replacement:"x",Content:"x"}'; }

    echo "Antigravity, ordinary work"
    ask allow - "an ordinary command" run_command "$(cmd 'git status')"
    ask allow - "an ordinary file write" write_file "$(file "$wt/notes.txt")"

    echo "Antigravity, one call for each check"
    ask deny block-station-load-test "a parallel xargs run in a marked worker session" run_command \
        "$(cmd 'seq 9 | xargs -P 8 -n1 echo')" HIMMEL_CONSOLE_LEG=t3
    ask deny block-unbounded-tmp-walk "a walk of the whole scratch folder" run_command \
        "$(cmd "python3 -c \"import os; os.walk(os.path.expanduser('~/himmel_tmp'))\"")"
    ask deny block-worker-write-fence "a dispatched worker at the hook integrity folder" run_command \
        "$(cmd 'ls himmel/hook-integrity')" HIMMEL_WORKER=1
    ask deny guard-chief-ctl-role "a chief verb without chief proof" run_command "$(cmd 'chief-ctl ship 1')"
    ask deny guard-outside-issue-create "an issue in another project without a search" run_command \
        "$(cmd "gh issue create -R example-org/example-repo -t 'a scheduled run is lost after a restart'")"
    ask deny "release write-deny" "a write to a release record" write_file "$(file "$wt/release/v1/release.json")"
    ask deny guard-decision-number "a hand write of a decision record" write_file \
        "$(file "$wt/specs/decisions/verbatim-disposition-x.txt")"

    echo "Antigravity, two workers, one file"
    printf 'hold\n' >"$w/doc.md" || fail "fixture doc"
    first=AA-1
    second=BB-2
    ask allow - "the first worker writes the file" write_file "$(file "$wt/shared.txt")" \
        HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY="$first" HIMMEL_HOLD_DOC="$w/doc.md"
    ask deny "is held by $first" "the second worker writes the same file" write_file "$(file "$wt/shared.txt")" \
        HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY="$second" HIMMEL_HOLD_DOC="$w/doc.md"

    local t3d="$w/user/.t3"
    t3d="$t3d/userdata"
    mkdir -p "$t3d" || fail "fixture settings folder"
    printf '{"providerInstances":{}}\n' >"$t3d/settings.json"
    export BUSY_LOOP_LOG="$w/busy.jsonl"
    export HIMMEL_ROUTE_LEDGER="$w/routes.jsonl"
    export HIMMEL_ROUTE_CLASS="himmel-code"

    query() { jq -cn --arg q "$1" '{query:$q}'; }
    brief() { jq -cn --arg t "$1" '{task:$t,role:"design",target:{providerInstanceId:"antigravity",model:"gemini-4-neon",options:[{id:"thought_level",value:"high"}]}}'; }
    ran() {
        jq -cn --argjson a "$1" --arg cwd "$wt" '{hookEventName:"PostToolUse",conversationId:"ev",cwd:$cwd,toolCall:{id:"c2",name:"mcp_t3-code_delegate_task",args:$a}}' |
            bash "$mine/scripts/hooks/antigravity-hook-adapter.sh" >/dev/null 2>"$w/err"
    }
    local fake="" nonce="R-0a1b2c3d4e5f" plain="" good=""
    fake="ghp_$(printf 'a%.0s' {1..36})"
    plain="$(printf 'ROUTE: design\nREASON: a fixture brief')"
    good="$(printf '%s\nRETASK CHANNEL: %s' "$plain" "$nonce")"

    echo "Antigravity, web search, busy loop and delegated brief"
    ask allow - "a loop that sleeps" run_command "$(cmd 'while true; do sleep 1; done')"
    ask allow - "an ordinary search" search_web "$(query 'how long is a token')"
    ask deny block-token-shaped-web-query "a search holding a token shape" search_web "$(query "what is $fake")"
    ask deny "busy-loop guard" "a loop that never sleeps" run_command "$(cmd 'while true; do :; done')"
    ask deny "no RETASK block" "a brief without the block" mcp_t3-code_delegate_task "$(brief "$plain")"
    ask allow - "a brief with a fresh nonce" mcp_t3-code_delegate_task "$(brief "$good")"
    ran "$(brief "$good")"
    ask deny "already used" "the same nonce after the delegation ran" mcp_t3-code_delegate_task "$(brief "$good")"
}

codex_shell() {
    local w="$w/codex"
    local mine="$w/himmel"
    mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
    cp -R scripts .codex "$mine/" || fail "fixture copy of the checkout"
    cp .claude/settings.json "$mine/.claude/" || fail "fixture copy of the Claude hooks"
    { git init -q -b feat/work "$mine" && git -C "$mine" add .claude .codex && git -C "$mine" commit -q -m init; } || fail "fixture repo"

    at "$w"

    entry() { jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command // empty' "$1"; }
    side() {
        local table="$1" payload="$2" hook="" out="" rc=0 verdict=allow seen=0
        while IFS= read -r hook; do
            seen=$((seen + 1))
            rc=0
            out="$(cd "$mine" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$mine" bash -c "$hook" 2>"$w/err")" || rc=$?
            case "$out" in *"no verdict"*) verdict=error; break ;; esac
            if [ "$rc" = 2 ] || printf '%s' "$out" | jq -es 'any(.[]; .hookSpecificOutput.permissionDecision == "deny" or .decision == "block")' >/dev/null 2>&1; then
                verdict=deny
            fi
        done < <(entry "$table")
        [ "$seen" -gt 0 ] || verdict=error
        echo "$verdict"
    }
    payload() { jq -cn --arg c "$1" --arg d "$mine" --arg s "$2" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}'; }
    ask() {
        local want="$1" label="$2" command="$3" claude="" codex=""
        claude="$(side "$mine/.claude/settings.json" "$(payload "$command" one)")"
        codex="$(side "$mine/.codex/hooks.json" "$(payload "$command" two)")"
        echo "$label: Claude $claude, Codex $codex (expected $want)"
        if [ "$claude" != "$want" ] || [ "$codex" != "$want" ]; then echo " [Codex: $label]" >>"$w/../bad"; fi
    }

    echo "Codex shell calls, beside Claude's"
    ask allow "an ordinary command" 'git status'
    ask deny "a first command" 'bash scripts/check-ci.sh | tail'
    ask deny "a second command" 'bus register x --role chief'
    ask deny "a third command" 'chief-ctl ship 1'
}

(antigravity) || exit 1
(codex_shell) || exit 1

bad="$(tr -d '\n' <"$w/bad")"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
