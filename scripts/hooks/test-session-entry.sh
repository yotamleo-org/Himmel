#!/usr/bin/env bash
# Promise: on Linux the end of a turn with nothing to do, and the note script at the end of a session with nothing to write, start at most 5 programs, and a turn that owes an answer is still held, so many agents at once do not slow down the person's computer.
# Usage: bash scripts/hooks/test-session-entry.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_DOC NEEDS_YOU_CHIEF_PROBE
export HOME="$t/home" XDG_RUNTIME_DIR="$t/run" HIMMEL_STOP_QUEUE_DIR="$t/queue" T3CODE_THREAD_ID=not-the-chief

mkdir -p "$t/bin" "$t/home" "$t/run" "$t/main/.git" "$t/main/scripts" "$t/linked/scripts" || exit 2
echo "gitdir: $t/main/.git" > "$t/linked/.git"
cp -R "$root/scripts/hooks" "$root/scripts/lib" "$t/main/scripts" && cp -R "$root/scripts/hooks" "$root/scripts/lib" "$t/linked/scripts" || exit 2
for name in sh bash node bun git jq python3 awk sed grep cut tr head tail wc cat date basename dirname find mktemp mkdir rm stat uname sha256sum shasum timeout; do
    real=$(type -P "$name") || continue
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$name" "$t/started" "$real" > "$t/bin/$name"
done
chmod +x "$t"/bin/* || exit 2

jq -r '.hooks.Stop[].hooks[].command' "$root/.claude/settings.json" > "$t/commands" && [ -s "$t/commands" ] || exit 2
bad=0
ok() { echo "PASS $1"; }
no() { echo "FAIL $1"; sed 's/^/    /' "$t/out" "$t/err"; bad=1; }

turn_end() {
    local line
    : > "$t/started"; : > "$t/out"; : > "$t/err"
    while IFS= read -r line; do
        echo sh >> "$t/started"
        CLAUDE_PROJECT_DIR="$t/$1" PATH="$t/bin:$PATH" /bin/sh -c "$line" < "$t/call" >> "$t/out" 2>> "$t/err"
    done < "$t/commands"
}
call() { jq -cn --arg m "$1" --arg f "$t/record.jsonl" '{session_id: "s1", hook_event_name: "Stop", stop_hook_active: false, last_assistant_message: $m, transcript_path: $f}' > "$t/call"; }
quiet() {
    local n
    turn_end "$1"
    n=$(wc -l < "$t/started" | tr -d ' ')
    if [ "$n" -le 5 ] && [ ! -s "$t/out" ] && [ ! -s "$t/err" ]; then ok "$2 ($n)"; else no "$2: $n programs, at most 5 and no word allowed"; fi
}

printf '%s\n' '{"type":"user","message":{"role":"user","content":"Repair the page."}}' > "$t/record.jsonl"
call "Done. Shall I go on?"
quiet linked "a turn in a linked worktree with nothing to do starts little"
quiet main "a turn in the main checkout with nothing to do starts little"

call $'Done.\n\nNeeds you: approve the restart.'
turn_end linked
if grep -q 'chief-ask-mirror-' "$t/queue/queue.jsonl" 2>/dev/null; then ok "a line for the operator is handed on"; else no "a line for the operator is handed on"; fi

jq -cn --arg m $'[T3 Code: this message came through T3 Code\'s tools, not from the user typing in this chat.]\n\n[telegram from=1001 chat=1001] status?' \
    '{type: "user", message: {role: "user", content: $m}}' > "$t/record.jsonl"
call "All is well."
turn_end main
if [ "$(jq -r .decision "$t/out" 2>/dev/null)" = block ]; then ok "a turn that owes a Telegram answer is held"; else no "a turn that owes a Telegram answer is held"; fi

echo "echo '{\"decision\":\"block\",\"reason\":\"one\"}'" > "$t/main/scripts/hooks/says-block.sh"
echo 'exit 1' > "$t/main/scripts/hooks/fails.sh"
if node "$t/main/scripts/hooks/session-entry.mjs" "$t/main/scripts/hooks/says-block.sh" "$t/main/scripts/hooks/fails.sh" < "$t/call" > "$t/out" 2> "$t/err" && [ "$(jq -r .reason "$t/out")" = one ]; then ok "a check that fails does not undo the hold of another"; else no "a check that fails does not undo the hold of another"; fi

call $'Needs you: approve the restart.'
mkdir "$t/run/himmel-queue-lock" && touch "$t/run/himmel-queue-lock/token"
for name in stop-chief-idle-guard.sh stop-chief-ask-mirror.sh; do ln -sf "$root/scripts/hooks/$name" "$t/linked/scripts/hooks/$name" || exit 2; done
turn_end linked
if [ "$(jq -s 'map(select(.decision == "block")) | length' "$t/out" 2>/dev/null)" = 0 ] && grep -q 'stop-chief-idle-guard.sh was NOT run' "$t/out" && grep -q 'stop-chief-ask-mirror.sh was NOT run' "$t/out"; then
    ok "two notices are both shown and hold nothing"; else no "two notices are both shown and hold nothing"; fi
env -u XDG_RUNTIME_DIR CLAUDE_PROJECT_DIR="$t/linked" bash -c 'printf "{}" | node "$1/hooks/session-entry.mjs" "$1/hooks/stop-chief-idle-guard.sh"' _ "$t/linked/scripts" > "$t/out" 2> "$t/err"
if [ -s "$t/out" ] || [ -s "$t/err" ]; then ok "without a runtime folder the idle guard always starts"; else no "without a runtime folder the idle guard always starts"; fi
echo 'echo started' > "$t/main/scripts/hooks/stop-chief-telegram-reply.sh"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"Repair the page."}}' > "$t/record.jsonl"
call "Shall I go on?"
env -u T3CODE_THREAD_ID CLAUDE_PROJECT_DIR="$t/main" node "$t/main/scripts/hooks/session-entry.mjs" "$t/main/scripts/hooks/stop-chief-telegram-reply.sh" < "$t/call" > "$t/out" 2> "$t/err"
if [ -s "$t/out" ] || [ -s "$t/err" ]; then ok "a question from a session without a T3 thread id is always looked at"; else no "a question from a session without a T3 thread id is always looked at"; fi

session_end() {
    : > "$t/started"; : > "$t/out"; : > "$t/err"
    jq -cn --arg f "$t/record.jsonl" --arg c "$2" '{session_id: "s-1", hook_event_name: "SessionEnd", transcript_path: $f, cwd: $c}' > "$t/call"
    echo bash >> "$t/started"
    CLAUDE_PROJECT_DIR="$t/main" LUNA_VAULT_PATH="$t/vault" PATH="$t/bin:$PATH" bash "$root/scripts/hooks/end-session-wiki.sh" < "$t/call" >> "$t/out" 2>> "$t/err"
    n=$(wc -l < "$t/started" | tr -d ' ')
    if [ "$n" -le 5 ] && grep -qs "$3" "$HOME"/.claude/logs/end-session-wiki/*.log && [ ! -e "$t/vault/sessions" ]; then ok "$1 ($n)"; else no "$1: $n programs, at most 5, a line in the log and no note"; fi
    rm -rf "$HOME/.claude/logs"
}
mkdir -p "$t/vault" "$t/main/.claude"
session_end "the end of a session without a folder starts little" "" "payload missing 'cwd'"
mkdir -p "$HOME/.claude/logs/end-session-wiki/captured/s-1-$(printf s-1 | cksum | cut -d' ' -f1)"
session_end "the second end of a session starts little" "$t/main" "already captured"
echo '{"min_duration_seconds": 60}' > "$t/main/.claude/end-session-wiki.json"
printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$t/record.jsonl"
session_end "the end of a session that is too short starts little" "$t/main" "< min 60s"
exit "$bad"
