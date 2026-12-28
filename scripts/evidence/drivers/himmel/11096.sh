#!/usr/bin/env bash
# evidence: in a Himmel workspace the Antigravity adapter refuses one call for each of eight checks it did not run before, and still lets an ordinary command and an ordinary write through.
# not-shown: a live Antigravity thread, which the sandbox has no model or T3 Code to run
# not-shown: macOS
# verify: feature
# mutate: scripts/hooks/antigravity-hook-adapter.sh::block-worker-write-fence.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
command -v python3 >/dev/null 2>&1 || fail "python3 is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-11096.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

unset HIMMEL_WORKER HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_SIGNER HIMMEL_RELEASE_MANAGER HIMMEL_SESSION_CLASS HANDOVER_DIR
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mine="$w/himmel"
wt="$w/worktree"
mkdir -p "$mine/.claude" "$w/user" || fail "fixture folders"
cp -R scripts "$mine/scripts" || fail "fixture copy of scripts"
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n' >"$mine/.claude/settings.json"
{ git init -q -b main "$mine" && git -C "$mine" add .claude && git -C "$mine" commit -q -m init; } || fail "fixture repo"
git -C "$mine" worktree add -q -b feat/work "$wt" || fail "fixture worktree"

export HOME="$w/user"
export HIMMEL_ANTIGRAVITY_PROJECT_DIR="$mine"
export HIMMEL_HOOK_INTEGRITY_DIR="$w/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$w/baseline"
export RUN_HOOK_CHAIN_RUN_LOG="$w/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$w/skips.jsonl"

bad=""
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
    [ "$got" = "$want" ] || bad="$bad [$label]"
}
cmd() { jq -cn --arg c "$1" '{CommandLine:$c}'; }
file() { jq -cn --arg p "$1" '{Path:$p,Target:"ok",Replacement:"x",Content:"x"}'; }

echo "ordinary work"
ask allow - "an ordinary command" run_command "$(cmd 'git status')"
ask allow - "an ordinary file write" write_file "$(file "$wt/notes.txt")"

echo "one call for each check"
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

echo "two workers, one file"
printf 'hold\n' >"$w/doc.md" || fail "fixture doc"
first=AA-1
second=BB-2
ask allow - "the first worker writes the file" write_file "$(file "$wt/shared.txt")" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY="$first" HIMMEL_HOLD_DOC="$w/doc.md"
ask deny "is held by $first" "the second worker writes the same file" write_file "$(file "$wt/shared.txt")" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY="$second" HIMMEL_HOLD_DOC="$w/doc.md"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
