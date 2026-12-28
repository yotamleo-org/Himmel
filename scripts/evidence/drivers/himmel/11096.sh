#!/usr/bin/env bash
# evidence: In a Himmel checkout the shell entry of Codex refuses what the Claude side refuses, and still lets an ordinary command through.
# verify: feature
# mutate: .codex/hooks.json:14
# not-shown: that a real Codex loads the shell entry and asks its user to approve it; only a real Codex shows the loading
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
command -v node >/dev/null 2>&1 || fail "node is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-11096.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

unset HIMMEL_WORKER HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_SIGNER HIMMEL_RELEASE_MANAGER HIMMEL_SESSION_CLASS HANDOVER_DIR
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mine="$w/himmel"
mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
cp -R scripts .codex "$mine/" || fail "fixture copy of the checkout"
cp .claude/settings.json "$mine/.claude/" || fail "fixture copy of the Claude hooks"
{ git init -q -b feat/work "$mine" && git -C "$mine" add .claude .codex && git -C "$mine" commit -q -m init; } || fail "fixture repo"

export HOME="$w/user"
export HIMMEL_HOOK_INTEGRITY_DIR="$w/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$w/baseline"
export RUN_HOOK_CHAIN_RUN_LOG="$w/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$w/skips.jsonl"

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

bad=""
payload() { jq -cn --arg c "$1" --arg d "$mine" --arg s "$2" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}'; }
ask() {
    local want="$1" label="$2" command="$3" claude="" codex=""
    claude="$(side "$mine/.claude/settings.json" "$(payload "$command" one)")"
    codex="$(side "$mine/.codex/hooks.json" "$(payload "$command" two)")"
    echo "$label: Claude $claude, Codex $codex (expected $want)"
    if [ "$claude" != "$want" ] || [ "$codex" != "$want" ]; then bad="$bad [$label]"; fi
}

ask allow "an ordinary command" 'git status'
ask deny "a first command" 'bash scripts/check-ci.sh | tail'
ask deny "a second command" 'bus register x --role chief'
ask deny "a third command" 'chief-ctl ship 1'

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
