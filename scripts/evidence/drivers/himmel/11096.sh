#!/usr/bin/env bash
# evidence: The Antigravity adapter refuses one call for each of five checks, a file read of a secret file and a token-shaped web search, the Codex shell entry refuses what the Claude side refuses, and both still let ordinary work through.
# verify: feature
# mutate: scripts/hooks/antigravity-hook-adapter.sh::block-token-shaped-web-query.sh \
# not-shown: a live Antigravity thread, which the sandbox has no model or T3 Code to run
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
    cp -R scripts "$mine/scripts" || fail "fixture copy of scripts"
    mkdir -p "$mine/marketplace/plugins/himmel-ops/hooks" || fail "fixture folders"
    cp -R marketplace/plugins/himmel-ops/hooks/. "$mine/marketplace/plugins/himmel-ops/hooks/" || fail "fixture copy of the plugin rules"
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
    ask allow - "an ordinary web search" search_web "$(jq -cn '{query:"ghp token prefix"}')"

    echo "Antigravity, one call for each check"
    ask deny secret "a shell read of a secret file" run_command "$(cmd 'cat /srv/project/.env')"
    ask deny destructive "a recursive delete" run_command "$(cmd 'rm -rf /srv/x')"
    ask deny privileged "a privileged container" run_command "$(cmd 'docker run --privileged alpine sh')"
    ask deny destroy "a teardown of machines" run_command "$(cmd 'terraform destroy')"
    ask deny stash "a git stash" run_command "$(cmd 'git stash push -m x')"
    ask deny secret "a file read of a secret file" read_file "$(jq -cn '{Path:"/srv/project/.env"}')"
    ask deny "token-shaped string" "a search holding a token shape" search_web "$(jq -cn --arg q "what is ghp_$(printf 'a%.0s' {1..36})" '{query:$q}')"
}

codex_shell() {
    local w="$w/codex"
    local mine="$w/himmel"
    mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
    cp -R scripts .codex "$mine/" || fail "fixture copy of the checkout"
    cp .claude/settings.json "$mine/.claude/" || fail "fixture copy of the Claude hooks"
    { git init -q -b feat/work "$mine" && git -C "$mine" add .claude .codex && git -C "$mine" commit -q -m init; } || fail "fixture repo"

    at "$w"

    entry() { jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash" or .matcher == ".*") | .hooks[].command // empty' "$1"; }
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
    ask deny "a read of a secret file" 'cat .env'
    ask deny "a recursive delete" 'rm -rf /srv/x'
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
