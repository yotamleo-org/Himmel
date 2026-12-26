#!/usr/bin/env bash
# evidence: A Telegram line delivered to a T3 thread, idle or mid-turn, that got neither chief-route.ts reply nor ack stops the end of the turn with both commands named. A reply or an ack that ran lets it end; a quoted tag, a command that printed no success line, another chat or a failed ack does not count.
# verify: fix
# mutate: scripts/hooks/stop-chief-telegram-reply.sh::t3) t3_idx="$idx"
# not-shown: a live Claude Code session calling the Stop hook (https://docs.claude.com/en/docs/claude-code/hooks), a real T3 delivery, a real Telegram chat, and the ack verb itself, which another change adds
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
hook="$PWD/scripts/hooks/stop-chief-telegram-reply.sh"
command -v jq >/dev/null 2>&1 || setup "jq is missing"
[ -f "$hook" ] || setup "the hook is absent"

w="$(mktemp -d "${TMPDIR:?}/ev-10258.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
T="$w/transcript.jsonl"

banner="[T3 Code: this message came through T3 Code's tools, not from the user typing in this chat.]"
line='[telegram from=1001 chat=-5551] status?'
msg="$(printf '%s\n\n%s' "$banner" "$line")"
route='bun scripts/telegram/chief-route.ts'

idle() { jq -cn --arg t "$1" '{type:"user",message:{role:"user",content:$t},promptSource:"sdk"}' > "$T"; }
midturn() {
    jq -cn '{type:"user",message:{role:"user",content:"check the PRs"}}' > "$T"
    jq -cn --arg t "$msg" '{type:"attachment",attachment:{type:"queued_command",prompt:$t}}' >> "$T"
}
ran() {
    jq -cn --arg c "$1" '{type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"t1",name:"Bash",input:{command:$c}}]}}' >> "$T"
    jq -cn --arg o "$2" --argjson e "${3:-false}" '{type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:"t1",content:$o,is_error:$e}]}}' >> "$T"
}
stop() {
    out="$(jq -cn --arg p "$T" '{transcript_path:$p,stop_hook_active:false,last_assistant_message:"done"}' | env -u HIMMEL_CONSOLE_LEG bash "$hook")" || fail "the hook exited non-zero"
}
blocks() {
    stop
    case "$out" in *'"block"'*'reply --kind chief-reply'*' ack'*) echo "   blocks: $1" ;; *) fail "no block naming reply and ack: $1" ;; esac
}
ends() {
    stop
    [ -z "$out" ] || fail "blocked: $1"
    echo "   ends:   $1"
}

idle "$msg"; blocks "delivery to an idle thread, no answer"
midturn; blocks "delivery during a running turn, no answer"
idle "$msg"; ran "$route ack" 'acked -5551 7'; ends "idle delivery, then ack"
midturn; ran "$route reply -5551 ok" escalate; ends "mid-turn delivery, then reply"
idle "$msg"; ran "echo '$route ack'" "$route ack"; blocks "the ack was only quoted"
idle "$msg"; ran "$route ack" 'acked -5551 7' true; blocks "the ack failed"
idle "$msg"; ran "$route reply -7000 ok" escalate; blocks "the reply went to another chat"
idle "$(printf '[T3 Code: the agent in T3 thread "x" sent this message, not the user.]\n\n%s' "$line")"; ends "another thread's message quoting the tag"
echo "EVIDENCE-CLAIM holds"
