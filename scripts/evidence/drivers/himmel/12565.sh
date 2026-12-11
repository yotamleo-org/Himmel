#!/usr/bin/env bash
# evidence: outside Himmel the Antigravity adapter lets a repo commit and write its own files, settings included, and still refuses a write into a Himmel checkout.
# not-shown: a live Antigravity thread, which the sandbox has no model or T3 Code to run
# not-shown: the self-protect of the user's own agent folders, covered by the adapter e2e suite, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-12565.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
mine="$w/himmel"
other="$w/other-project"
mkdir -p "$mine/.claude" "$other/.claude" || fail "fixture folders"
cp -R scripts "$mine/scripts" || fail "fixture copy of scripts"
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n' >"$mine/.claude/settings.json"
printf '{}\n' >"$other/.claude/settings.json"
for d in "$mine" "$other"; do
    { git init -q -b main "$d" && git -C "$d" add .claude && git -C "$d" commit -q -m init; } || fail "fixture repo"
done

export HIMMEL_ANTIGRAVITY_PROJECT_DIR="$mine"
export HIMMEL_HOOK_INTEGRITY_DIR="$w/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$w/baseline"
export RUN_HOOK_CHAIN_RUN_LOG="$w/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$w/skips.jsonl"

bad=""
ask() {
    local want="$1" label="$2" payload="" out="" dec="" got=allow
    payload="$(jq -cn --arg t "$3" --argjson a "$4" --arg cwd "$other" '{hookEventName:"PreToolUse",conversationId:"ev",cwd:$cwd,toolCall:{id:"c1",name:$t,args:$a}}')"
    out="$(printf '%s' "$payload" | bash "$mine/scripts/hooks/antigravity-hook-adapter.sh" 2>"$w/err")" || got=error
    if [ -n "$out" ]; then
        if [ "$got" = allow ] && dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)" && [ "$dec" = deny ]; then got=deny; else got=error; fi
    fi
    echo "$label -> $got (expected $want)"
    [ "$got" = "$want" ] || bad="$bad [$label]"
}
cmd() { jq -cn --arg c "$1" '{CommandLine:$c}'; }

echo "a session in another project, on its main branch"
ask allow "touch new.txt" run_command "$(cmd 'touch new.txt')"
ask allow "git commit -m change" run_command "$(cmd 'git commit -m change')"
ask allow "edit the project's own .claude/settings.json" edit_file \
    "$(jq -cn --arg p "$other/.claude/settings.json" '{Path:$p,Target:"{}",Replacement:"{ }"}')"
echo "the same session aiming at a Himmel checkout"
ask deny "touch a file in the Himmel main checkout" run_command "$(cmd "touch $mine/new.txt")"
ask deny "write the Himmel checkout's settings.json" write_file \
    "$(jq -cn --arg p "$mine/.claude/settings.json" '{Path:$p,Content:"{}"}')"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
