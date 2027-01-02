#!/usr/bin/env bash
# bash 3.2-safe.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
HOOK="$HOOKS/stop-chief-telegram-reply.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: no jq on PATH"; exit 0; }

pass=0; fail=0
export NEEDS_YOU_CHIEF_PROBE=false
ok()   { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

TMP="$(mktemp -d -t stop-chief-telegram-reply-test.XXXXXX)" || { echo "setup: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
OUTDIR="$TMP/tasks"
mkdir -p "$OUTDIR" "$TMP/main/.git"
P="$TMP/payload.json"

AQ_LINE2='- 08:30 from=__chat__ (operator upd 240464007): operator is BACK at keyboard. Send any owed asks/sudo codes now and a short status (16AP readiness answer, 5431 conflict, 5470 review, N6412).'
BRIDGE_LINE='- 08:30 [telegram from=1001 chat=1001] status?'
SCRIPT_LINE='- 07:00Z [steering-cull] 2 steering notes culled'
REPLY_CMD="bun \"$REPO/scripts/telegram/chief-route.ts\" reply --kind chief-reply operator \"status\""

add() { printf '%s\n' "$1" >> "$T"; }
notif_text() {
    printf '<task-notification>\n<task-id>b%s</task-id>\n<tool-use-id>toolu_%s</tool-use-id>\n<output-file>%s</output-file>\n<status>completed</status>\n<summary>Background command "chief-wait" completed (exit code 0)</summary>\n</task-notification>' "$2" "$2" "$1"
}
u_notif() {
    add "$(jq -cn --arg t "$(notif_text "$1" "${2:-1}")" \
        '{type:"user",message:{role:"user",content:$t},origin:{kind:"task-notification"},promptSource:"system",turnOrigin:"task_notification"}')"
}
blob_notif() {
    add "$(jq -cn --arg t "$(notif_text "$1" "${2:-1}")" \
        '{type:"api-request-blob",hash:"h1",message:{role:"user",content:[{type:"text",text:$t}]}}')"
}
queued_notif() {
    add "$(jq -cn --arg t "$(notif_text "$1" "${2:-1}")" \
        '{type:"attachment",attachment:{type:"queued_command",prompt:$t,commandMode:"task-notification",origin:{kind:"task-notification"}}}')"
}
u_prompt() { add "$(jq -cn --arg t "$1" '{type:"user",message:{role:"user",content:$t},promptSource:"user"}')"; }
u_result() {
    add "$(jq -cn --arg t "$1" \
        '{type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:"toolu_r",content:$t}]},sourceToolAssistantUUID:"a1"}')"
}
a_bash() {
    add "$(jq -cn --arg c "$1" \
        '{type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"toolu_b",name:"Bash",input:{command:$c,description:"d"}}]}}')"
}
a_call() {
    add "$(jq -cn --arg c "$1" --arg i "$2" '{type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:$i,name:"Bash",input:{command:$c}}]}}')"
    add "$(jq -cn --arg i "$2" --arg o "${3-escalate}" --argjson e "${4:-false}" '{type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:$i,content:$o,is_error:$e}]}}')"
}
a_text() { add "$(jq -cn --arg t "$1" '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:$t}]}}')"; }
blob_bash() {
    add "$(jq -cn --arg c "$1" \
        '{type:"api-request-blob",hash:"h2",message:{role:"assistant",content:[{type:"tool_use",id:"toolu_x",name:"Bash",input:{command:$c}}]}}')"
}
att_hook() { add '{"type":"attachment","attachment":{"type":"hook_success","hookName":"PostToolUse:Bash","content":""}}'; }
summary()  { add '{"type":"system","subtype":"stop_hook_summary","hookCount":3,"hookInfos":[],"hookErrors":[],"preventedContinuation":false,"stopReason":"","hasOutput":false,"level":"suggestion"}'; }
after_stop() {
    add '{"type":"system","subtype":"turn_duration","isMeta":false,"durationMs":1000,"messageCount":4}'
    add '{"type":"queue-operation","operation":"dequeue"}'
}
meta_skill() {
    add "$(jq -cn --arg t "$1" \
        '{type:"user",isMeta:true,sourceToolUseID:"toolu_s",message:{role:"user",content:[{type:"text",text:("Base directory for this skill: /x\n\n" + $t)}]}}')"
}
meta_peer() {
    add "$(jq -cn --arg t "$1" '{type:"user",isMeta:true,origin:{kind:"peer"},turnOrigin:"peer",message:{role:"user",content:$t}}')"
}

ofile() {
    local f="$OUTDIR/$1.output"; shift
    printf '%s\n' "$@" > "$f"
    printf '%s' "$f"
}
new_t() { T="$TMP/$1.jsonl"; : > "$T"; }

mkpayload() {
    jq -cn --arg tp "$1" --argjson sa "${2:-false}" --arg lm "${3:-The status is written above.}" \
        '{session_id:"s-10258",transcript_path:$tp,cwd:"/x",permission_mode:"default",hook_event_name:"Stop",stop_hook_active:$sa,last_assistant_message:$lm}' > "$P"
}
run_hook() {
    OUT="$(env -u HIMMEL_CONSOLE_LEG CLAUDE_PROJECT_DIR="$TMP/main" "$@" node "$HOOKS/session-entry.mjs" "$HOOK" < "$P" 2>"$TMP/err")"
    RC=$?
}
expect_block() {
    if [ ! -f "$HOOK" ]; then bad "$1 (hook missing)"; return; fi
    if [ "$RC" -ne 0 ]; then bad "$1 (rc=$RC)"; return; fi
    if [ "$(printf '%s\n' "$OUT" | grep -c '')" = 1 ] \
        && printf '%s' "$OUT" | jq -e '(keys == ["decision","reason"]) and .decision == "block" and (.reason | type) == "string"' >/dev/null 2>&1; then
        ok "$1"
    else
        bad "$1 (stdout: $(printf '%s' "$OUT" | head -c 200))"
    fi
}
expect_none() {
    if [ ! -f "$HOOK" ]; then bad "$1 (hook missing)"; return; fi
    if [ "$RC" -ne 0 ]; then bad "$1 (rc=$RC)"; return; fi
    if [ -z "$OUT" ]; then ok "$1"; else bad "$1 (stdout: $(printf '%s' "$OUT" | head -c 200))"; fi
}

r1_head() {
    a_text "Previous turn done."
    summary
    after_stop
    u_notif "$1" 7
    blob_notif "$1" 7
}
r1_body() {
    a_bash "grep -E \"^WAKE|absorbed\" $1"
    att_hook
    u_result "WAKE telegram"
    a_bash "tail -4 /home/op/.claude/handover/bridge/consoles/AQ-chief.md"
    att_hook
    u_result "$(printf '%s\n%s' "$SCRIPT_LINE" "$AQ_LINE2")"
    a_bash "gh pr view 5431 --json state"
    u_result '{"state":"OPEN"}'
    a_bash "bash scripts/handover/chief-kit/chief-wait.sh /home/op/inbox.md --doc /x/AQ-chief.md --token t"
    u_result "Command running in background with ID: b8"
}
r1_tail() { a_text "Status: 5431 conflict open, 5470 in review, N6412 running."; }
build_r1() {
    local of
    of="$(ofile "$1" "WAKE telegram" "$AQ_LINE2")"
    new_t "$1"
    r1_head "$of"
    r1_body "$of"
}

echo "== stop-chief-telegram-reply =="

build_r1 r1; r1_tail; mkpayload "$T"; run_hook
expect_block "R1 the 11-16 turn with no routed reply blocks"
R1_T="$T"

build_r1 r1b; blob_bash "$REPLY_CMD"; r1_tail; mkpayload "$T"; run_hook
expect_block "R1b a blob-only chief-route reply does not count"

build_r1 r2; a_call "$REPLY_CMD" c2 escalate; r1_tail; mkpayload "$T"; run_hook
expect_none "R2 a chief-route reply after the wake lets the stop through"

mkpayload "$R1_T" true; run_hook
expect_none "R3 stop_hook_active true lets the stop through"
mkpayload "$R1_T"; run_hook HIMMEL_CONSOLE_LEG=1
expect_none "R3 HIMMEL_CONSOLE_LEG=1 (a worker) lets the stop through"
mkpayload "$R1_T" false "Status below.
1. Needs you: approve 5431"; run_hook
expect_none "R3 a reply holding Needs you: lets the stop through"

of="$(ofile r4 "WAKE telegram" "$BRIDGE_LINE")"
new_t r4; a_text "Previous."; summary; after_stop
u_prompt "carry on"; a_call "$REPLY_CMD" c3 escalate; queued_notif "$of" 4; r1_tail
mkpayload "$T"; run_hook
expect_block "R4 a reply before the wake does not count"

of="$(ofile r5 "WAKE telegram" "$SCRIPT_LINE")"
new_t r5; u_notif "$of" 5
a_bash "tail -4 /home/op/inbox.md"; u_result "$(printf '%s\n%s' "- 06:10 [telegram from=1001 chat=1001] old question" "$SCRIPT_LINE")"
r1_tail; mkpayload "$T"; run_hook
expect_none "R5 a script-only wake and an inbox tail do not block"

row_form() {
    local of
    of="$(ofile "$1" "WAKE telegram" "$2")"
    new_t "$1"; u_notif "$of" 6; a_bash "git status"; u_result "clean"; r1_tail
    mkpayload "$T"; run_hook
}
row_form r6a "$BRIDGE_LINE";                                                   expect_block "R6 bridge form [telegram from= chat=] blocks"
row_form r6b "- 08:30 from=__chat__ (operator upd 1): status?";                expect_block "R6 relay form from=__chat__ blocks"
row_form r6c "- 08:30 [voice satellite=assist_satellite.s1 UNVERIFIED-SPEAKER] status?"; expect_block "R6 voice form [voice satellite= blocks"
of="$(ofile r6d "WAKE telegram" "$BRIDGE_LINE")"
new_t r6d; u_notif "$of" 6; a_call "bun \"$REPO/scripts/telegram/chief-route.ts\" send-file 1001 /x/report.html" c6 "queued /x/outbox.jsonl"; r1_tail
mkpayload "$T"; run_hook
expect_none "R6 chief-route send-file after the wake counts as a reply"

of="$(ofile r7 "WAKE telegram" "$BRIDGE_LINE")"
new_t r7; u_notif "$of" 7; r1_tail; mkpayload "$T"; run_hook
expect_block "R7 an output-file wake with no Bash blocks"

new_t r8; u_prompt "$(printf 'WAKE telegram\n%s' "$BRIDGE_LINE")"; r1_tail; mkpayload "$T"; run_hook
expect_block "R8 a stream wake in the prompt text blocks"

of="$(ofile r9a "WAKE telegram" "$BRIDGE_LINE")"
of2="$(ofile r9b "WAKE tick" "workers=N1:FRESH")"
new_t r9; u_notif "$of" 91; a_text "Seen."; u_notif "$of2" 92; a_text "Tick seen."
mkpayload "$T"; run_hook
expect_none "R9 a new turn with only a tick wake does not block"

of="$(ofile r9c "WAKE telegram" "$BRIDGE_LINE")"
new_t r9b; u_notif "$of" 93; a_text "Seen."; summary
a_bash "git status"; u_result "clean"; a_text "Done."
mkpayload "$T"; run_hook
expect_none "R9b a wake before the last stop_hook_summary does not block"

OUT="$(env -u HIMMEL_CONSOLE_LEG CLAUDE_PROJECT_DIR="$TMP/main" node "$HOOKS/session-entry.mjs" "$HOOK" < /dev/null 2>/dev/null)"; RC=$?
expect_none "R10 empty stdin"
printf 'not json' > "$P"; run_hook
expect_none "R10 a payload that is not JSON"
printf '{"session_id":"s","hook_event_name":"Stop","stop_hook_active":false}' > "$P"; run_hook
expect_none "R10 no transcript_path"
mkpayload "$TMP/no-such-transcript.jsonl"; run_hook
expect_none "R10 a missing transcript"
new_t r10junk; printf 'junk\n{not json\n42\n"str"\n' > "$T"; mkpayload "$T"; run_hook
expect_none "R10 a transcript of junk lines"
NOJQ="$TMP/nojq-bin"; mkdir -p "$NOJQ"
for tool in bash env date tail head wc cat timeout grep tr dirname sleep; do
    tp="$(command -v "$tool" 2>/dev/null)" && ln -s "$tp" "$NOJQ/$tool"
done
mkpayload "$R1_T"; OUT="$(env -u HIMMEL_CONSOLE_LEG PATH="$NOJQ" bash "$HOOK" < "$P" 2>"$TMP/err")"; RC=$?
expect_none "R10 jq off PATH"
real="$(ofile r10real "WAKE telegram" "$BRIDGE_LINE")"
new_t r10real; u_notif "$real" 10; r1_tail; mkpayload "$T"; run_hook
expect_block "R10 the symlink's target, named by its real path, blocks"
if ln -s "$real" "$OUTDIR/r10link.output" && [ -L "$OUTDIR/r10link.output" ]; then
    new_t r10link; u_notif "$OUTDIR/r10link.output" 10; r1_tail; mkpayload "$T"; run_hook
    expect_none "R10 an output file that is a symlink is not read"
else
    bad "R10 setup: the symlink fixture could not be made"
fi

pad_line="$(jq -cn --arg t "$(printf '%04096d' 0)" '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:$t}]}}')"
pad() { yes "$pad_line" | head -n "$1" >> "$T"; }  # read-sink-ok: $1 is a line count and $T a fixture under the suite's own mktemp dir
new_t r11a; pad 10240; T_SAVE="$T"
build_r1 r11a_turn; cat "$T" >> "$T_SAVE"; T="$T_SAVE"; r1_tail  # read-sink-ok: $T is a fixture the suite wrote under its own mktemp dir
mkpayload "$T"; SECONDS=0; run_hook; el=$SECONDS
expect_block "R11 a 40 MiB transcript with the turn at its end blocks"
if [ "$el" -le 3 ]; then ok "R11 the 40 MiB block came within 3 s (${el}s)"; else bad "R11 the 40 MiB block took ${el}s"; fi
of="$(ofile r11b "WAKE telegram" "$BRIDGE_LINE")"
new_t r11b; pad 2048; u_notif "$of" 11; pad 8192; r1_tail
mkpayload "$T"; SECONDS=0; run_hook; el=$SECONDS
expect_none "R11 a notification more than 8 MiB before the end is not seen (${el}s)"
of="$(ofile r11c "WAKE telegram" "$BRIDGE_LINE")"
new_t r11c; u_notif "$of" 12; r1_tail; mkpayload "$T"; run_hook
expect_block "R11 a 2 KiB transcript keeps its first line"

if command -v timeout >/dev/null 2>&1; then
    SLOW="$TMP/slow-bin"; mkdir -p "$SLOW"
    printf '#!/bin/sh\nexec sleep 30\n' > "$SLOW/jq"; chmod +x "$SLOW/jq"
    mkpayload "$R1_T"; SECONDS=0; run_hook PATH="$SLOW:$PATH"; el=$SECONDS
    expect_none "R11b a hanging jq gives no stdout"
    if [ "$el" -lt 10 ]; then ok "R11b the hook returned inside 10 s (${el}s)"; else bad "R11b the hook took ${el}s with a hanging jq"; fi
else
    printf '  SKIP R11b: no timeout binary on PATH\n'
fi

secret="ghp_""ABCDEFGHIJKLMNOPQRST"
of="$(ofile r12 "WAKE telegram" "- 08:30 [telegram from=1001 chat=1001] $secret SECRETWORD")"
new_t r12; u_notif "$of" 13; r1_tail; mkpayload "$T"; run_hook
expect_block "R12 a line holding a token still blocks"
case "$OUT" in
    *ghp_*|*SECRETWORD*) bad "R12 the reason quotes the operator line" ;;
    *) ok "R12 the reason quotes nothing of the line" ;;
esac

of="$(ofile r14 "WAKE telegram" "$BRIDGE_LINE")"
new_t r14; a_text "Previous."; summary; after_stop
u_prompt "check the PRs"; a_bash "gh pr list"; u_result "6378 OPEN"; queued_notif "$of" 14; r1_tail
mkpayload "$T"; run_hook
expect_block "R14 a queued_command notification with an operator line blocks"

of="$(ofile r15 "WAKE telegram" "$BRIDGE_LINE")"
new_t r15; u_notif "$of" 15; a_bash "git status"; u_result "clean"; meta_skill "Run the checks."; r1_tail
mkpayload "$T"; run_hook
expect_block "R15 a Skill-body isMeta entry does not start the turn"

of="$(ofile r15b1 "WAKE telegram" "$BRIDGE_LINE")"
of2="$(ofile r15b2 "WAKE telegram" "- 09:10 [telegram from=1001 chat=1001] and the CI?")"
new_t r15b; u_notif "$of" 151; a_call "$REPLY_CMD" c3 escalate; a_text "Answered."
meta_peer "LIVE from worker N1"; a_bash "git status"; u_result "clean"; queued_notif "$of2" 152; r1_tail
mkpayload "$T"; run_hook
expect_block "R15b an isMeta peer message starts the turn when no summary is in the window"

of="$(ofile r16a "WAKE telegram" "$BRIDGE_LINE")"
of2="$(ofile r16b "WAKE telegram" "- 09:10 [telegram from=1001 chat=1001] and the CI?")"
new_t r16; u_notif "$of" 161; a_call "$REPLY_CMD" c3 escalate; a_text "Answered."; summary; after_stop
meta_peer "LIVE from worker N1"; queued_notif "$of2" 162; r1_tail
mkpayload "$T"; run_hook
expect_block "R16 a queued wake after a summary and a peer message blocks"

BANNER="[T3 Code: this message came through T3 Code's tools, not from the user typing in this chat.]"
AGENT_BANNER='[T3 Code: the agent in T3 thread "aaaa" sent this message, not the user.]'
T3_LINE='[telegram from=1001 chat=-5551] status?'
T3_MSG="$(printf '%s\n\n%s' "$BANNER" "$T3_LINE")"
ACK_CMD="bun \"$REPO/scripts/telegram/chief-route.ts\" ack"
u_t3() { add "$(jq -cn --arg t "$1" '{type:"user",message:{role:"user",content:$t},promptSource:"sdk"}')"; }
q_t3() { add "$(jq -cn --arg t "$1" '{type:"attachment",attachment:{type:"queued_command",prompt:$t}}')"; }
t3_idle() { new_t "$1"; a_text "Previous."; summary; after_stop; u_t3 "$T3_MSG"; }
t3_mid()  { new_t "$1"; summary; after_stop; u_prompt "check the PRs"; a_call "gh pr list" g1; q_t3 "$T3_MSG"; }
stop_t()  { r1_tail; mkpayload "$T"; run_hook; }

REPLY_T3="bun \"$REPO/scripts/telegram/chief-route.ts\" reply --kind chief-reply -5551 \"status\""
ACKED='acked -5551 4242'
t3_idle t1; stop_t
expect_block "T1 a T3 delivery to an idle chief with no reply or ack blocks"
case "$OUT" in
    *'reply --kind chief-reply'*'chief-route.ts'*' ack'*) ok "T1 the reason names reply and ack" ;;
    *) bad "T1 the reason does not name both commands" ;;
esac
t3_mid t2; stop_t
expect_block "T2 a T3 delivery during a running turn with no reply or ack blocks"
for how in idle mid; do
    "t3_$how" "t3r$how"; a_call "$REPLY_T3" c1 escalate; stop_t
    expect_none "T3 a reply after the $how delivery lets the stop through"
    "t3_$how" "t3a$how"; a_call "$ACK_CMD" c1 "$ACKED"; stop_t
    expect_none "T3 an ack after the $how delivery lets the stop through"
done
t3_idle t4; a_call "$REPLY_T3 2>&1 | tail -2" c1 "$(printf 'a note\nescalate')"; stop_t
expect_none "T4 the success line among other output counts"
t3_idle t4b; a_call "bun scripts/telegram/chief-route.ts send-file -5551 /x/a.html" c1 "queued /x/outbox.jsonl"; stop_t
expect_none "T4 a queued send-file to the chat counts"
t3_idle t5; a_call "echo '$REPLY_T3'" c1 "$REPLY_T3"; stop_t
expect_block "T5 a quoted command prints no success line"
t3_idle t5b; a_call "git log --oneline -1" c1 escalate; stop_t
expect_block "T5 a success line from a call that does not name chief-route.ts does not count"
t3_idle t6; a_call "$ACK_CMD" c1 "$ACKED" true; stop_t
expect_block "T6 an error result does not count"
t3_idle t6c; a_call "$REPLY_T3 || true" c1 "[chief-route] send refused"; stop_t
expect_block "T6 a failed send hidden by the shell does not count"
t3_idle t6d; a_call "$REPLY_T3 &" c1 ""; stop_t
expect_block "T6 a send with no output does not count"
t3_idle t6e; a_call "${REPLY_T3/-5551/-7000}" c1 escalate; stop_t
expect_block "T6 a reply to another chat does not count"
t3_idle t6f; a_call "$ACK_CMD" c1 "acked -7000 4242"; stop_t
expect_block "T6 an ack of another chat does not count"
t3_idle t6b; a_call "$REPLY_T3" c1 "failed" true; a_call "$REPLY_T3" c2 escalate; stop_t
expect_none "T6 a retry that sent counts"
t3_idle t7; a_call "$ACK_CMD" c1 "$ACKED"; q_t3 "$T3_MSG"; stop_t
expect_block "T7 a second delivery after the ack blocks"
new_t t8; u_t3 "$(printf '%s\n\nWorker report: the line was\n%s' "$AGENT_BANNER" "$T3_LINE")"; stop_t
expect_none "T8 a worker message quoting the tag does not count"
new_t t8b; u_t3 "$(printf '%s\n\n%s' "$AGENT_BANNER" "$T3_LINE")"; stop_t
expect_none "T8 the tag under another thread's banner does not count"
new_t t8c; u_t3 "$(printf '%s\n\nSeen earlier:\n%s' "$BANNER" "$T3_LINE")"; stop_t
expect_none "T8 the tag below other text does not count"
new_t t8d; u_prompt "look"; a_call "t3 thread show x" c1; u_result "$T3_MSG"; stop_t
expect_none "T8 a tool result holding a delivery does not count"
t3_idle t9; mkpayload "$T" false "Needs you: approve"; run_hook
expect_block "T9 a Needs you: line in the pane does not answer a T3 delivery"

if command -v bun >/dev/null 2>&1; then
    LIST="$TMP/status"; mkdir -p "$LIST"
    printf '{"needs":"list.md"}\n' > "$LIST/work-import.json"
    printf '## Questions\n1. Buy it?\n\n## Done\n' > "$LIST/list.md"
    export NEEDS_YOU_DIR="$LIST"
    new_t n1; u_prompt "look"
    mkpayload "$T" false "Shall I merge it?"; run_hook NEEDS_YOU_CHIEF_PROBE=true
    expect_block "N1 a chief's question that names no point blocks"
    mkpayload "$T" false "Needs you 7: merge it?"; run_hook NEEDS_YOU_CHIEF_PROBE=true
    expect_block "N2 a point that does not stand on the list blocks"
    mkpayload "$T" false "Needs you 1: buy it?"; run_hook NEEDS_YOU_CHIEF_PROBE=true
    expect_none "N3 a standing point lets the stop through"
    mkpayload "$T" false "Shall I merge it?"; run_hook
    expect_none "N4 a session that is not a chief is let through"
    mkpayload "$T" true "Shall I merge it?"; run_hook NEEDS_YOU_CHIEF_PROBE=true
    expect_none "N5 the second stop is let through"
    t3_idle n6; mkpayload "$T" false "Shall I merge it?"; run_hook NEEDS_YOU_CHIEF_PROBE=true
    expect_block "N6 both checks give one block line"
    case "$OUT" in
        *'Needs you list'*' ALSO: A Telegram line'*) ok "N6 the reason names both" ;;
        *) bad "N6 the reason does not name both" ;;
    esac
    unset NEEDS_YOU_DIR
else
    echo "  SKIP N1-N6: no bun on PATH"
fi

SETTINGS="$REPO/.claude/settings.json"
NAME="stop-chief-telegram-reply.sh"
stop_n="$(jq --arg n "/$NAME" '[.hooks.Stop[]?.hooks[]?.command | select(contains($n))] | length' "$SETTINGS" 2>/dev/null)"
all_n="$(jq --arg n "/$NAME" '[.hooks[][]?.hooks[]?.command | select(contains($n))] | length' "$SETTINGS" 2>/dev/null)"
if [ "$stop_n" = 1 ] && [ "$all_n" = 1 ]; then ok "R13 settings.json wires the hook once, under Stop only"
else bad "R13 settings.json wiring count Stop=$stop_n all=$all_n (want 1 and 1)"; fi
sync_n="$(grep -E '^[[:space:]]*const SYNC_DECISION_HOOKS = ' "$HOOKS/stop-queue.test.mjs" | grep -o "'$NAME'" | grep -c '')"
if [ "$sync_n" = 1 ]; then ok "R13 SYNC_DECISION_HOOKS names the hook once"; else bad "R13 SYNC_DECISION_HOOKS count $sync_n (want 1)"; fi
end_n="$(sed -n '/^CLAUDE_END_ONLY=(/,/^)/p' "$REPO/scripts/codex/test-codex-hook-parity.sh" | grep -cE "^[[:space:]]*$NAME([[:space:]]|$)")"
if [ "$end_n" = 1 ]; then ok "R13 CLAUDE_END_ONLY names the hook once"; else bad "R13 CLAUDE_END_ONLY count $end_n (want 1)"; fi
grep -q "$NAME" "$HOOKS/wire-hook-bash.mjs"; order_rc=$?
case "$order_rc" in
    1) ok "R13 EXPECTED_SCRIPT_ORDER does not name the hook" ;;
    0) bad "R13 EXPECTED_SCRIPT_ORDER names the hook" ;;
    *) bad "R13 wire-hook-bash.mjs could not be read (grep rc=$order_rc)" ;;
esac
if node "$HOOKS/wire-hook-bash.mjs" --check "$SETTINGS" >"$TMP/wire.out" 2>&1; then ok "R13 wire-hook-bash.mjs --check passes"
else bad "R13 wire-hook-bash.mjs --check: $(head -c 300 "$TMP/wire.out")"; fi
mkdir -p "$TMP/home"
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || if HOME="$TMP/home" bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$HOOKS/stop-queue.test.mjs" >"$TMP/sq.out" 2>&1; then ok "R13 stop-queue.test.mjs passes"
else bad "R13 stop-queue.test.mjs fails: $(grep -E '^ *(not ok|✖) |AssertionError|!==' "$TMP/sq.out" | head -n 8 | tr -s ' \n' ' ')"; fi
if bash "$REPO/scripts/codex/test-codex-hook-parity.sh" >"$TMP/parity.out" 2>&1; then ok "R13 test-codex-hook-parity.sh passes"
else bad "R13 test-codex-hook-parity.sh fails: $(grep -m3 FAIL "$TMP/parity.out")"; fi

echo
echo "stop-chief-telegram-reply: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
