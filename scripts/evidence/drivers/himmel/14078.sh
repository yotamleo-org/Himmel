#!/usr/bin/env bash
# evidence: an Antigravity session reads a part of a long file, while the whole long file stays refused, also when it is asked for as a range
# verify: fix
# not-shown: a real Antigravity session (https://antigravity.google/docs), and macOS
# mutate: scripts/hooks/antigravity-hook-adapter.sh::+ (if $mt == "Read" and $last != null
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

adapter="$PWD/scripts/hooks/antigravity-hook-adapter.sh"
[ -f "$adapter" ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
w="$(mktemp -d "${HOME:?}/ev-14078.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" T3CODE_HOME="$w/t3" XDG_RUNTIME_DIR="$w/run" HIMMEL_ANTIGRAVITY_PROJECT_DIR="$PWD"
export RUN_HOOK_CHAIN_RUN_LOG="$w/runs.jsonl" RUN_HOOK_CHAIN_SKIP_LOG="$w/skips.jsonl" HIMMEL_ROUTE_LEDGER="$w/routes.jsonl"
export HIMMEL_HOOK_INTEGRITY_DIR="$w/integrity" HIMMEL_PRIMARY_BASELINE_DIR="$w/baseline" HIMMEL_ROUTE_CLASS="himmel-code"
export HIMMEL_CONSOLE_LEG=1 HIMMEL_READ_CLAMP_LINES=5
mkdir -p "$HOME" "$T3CODE_HOME/userdata" "$XDG_RUNTIME_DIR" "$w/project" || fail "fixture folders"
printf '{}\n' >"$w/t3/userdata/settings.json"
git -C "$w/project" init -q -b feat/made-up || fail "fixture repository"
mkdir "$w/project/.claude" || fail "fixture folder"
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n' >"$w/project/.claude/settings.json"
seq 1 10 >"$w/project/long.txt"

answer() {
    local out rc=0
    out=$(jq -cn --arg p "$w/project/long.txt" --arg d "$w/project" --argjson r "$1" \
        '{hookEventName:"PreToolUse",conversationId:"conv-1",cwd:$d,toolCall:{id:"call_1",name:"read_file",args:({Path:$p} + $r)}}' |
        bash "$adapter" 2>"$w/err") || rc=$?
    reason=$(jq -r '.reason // empty' <<<"$out" 2>/dev/null)
    reason=${reason//"$w"/SCRATCH}
    err=$(head -c 300 "$w/err")
    err=${err//"$w"/SCRATCH}
    got=broken
    if [ "$rc" = 0 ] && [ -z "$out" ]; then got="read"; fi
    if [ "$rc" = 0 ] && [ "$(jq -r '.decision // empty' <<<"$out" 2>/dev/null)" = deny ]; then got=refused; fi
    echo "$got: ten lines, limit five, asked for $1"
}

answer '{}'
[ "$got" = refused ] || fail "the whole long file is $got: $err"
grep -q "10 lines" <<<"$reason" || fail "the refusal is not the one about the size: $reason"
answer '{"StartLine":3,"EndLine":6}'
[ "$got" = read ] || fail "a part of four lines is $got: $reason"
answer '{"StartLine":1,"EndLine":10}'
[ "$got" = refused ] || fail "the whole long file asked for as a range is $got"
answer '{"StartLine":1}'
[ "$got" = refused ] || fail "everything from the first line on is $got"
echo "EVIDENCE-CLAIM holds"
