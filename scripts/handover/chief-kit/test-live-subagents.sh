#!/usr/bin/env bash
# scripts/handover/chief-kit/test-live-subagents.sh - suite:
# live-subagents.sh (the detector) and the wrap gate it backs,
# `chief.sh wrap`. The close gate's cases live in test-close-wrapped-worker.sh
# beside the rest of that script's cases.
#
# Hermetic: a fake ${CLAUDE_CONFIG_DIR}/projects tree holding one parent
# transcript and its subagents/ registry, shaped like Claude Code 2.1.295's
# (meta.json written at launch; the parent's `queue-operation` enqueue of a
# <task-notification> written when the child stops). HANDOVER_DIR is a scratch
# root, so the real queue locks are never touched.
#
# Platform guard: Linux bash 3.2+ (jq).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LS="$HERE/live-subagents.sh"
CHIEF="$HERE/../chief/chief.sh"
QL="$HERE/../queue-lock.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/lsa-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }
not_contains() { if grep -q -F -e "$3" <<< "$2"; then echo "FAIL - $1: output unexpectedly contains [$3]"; fails=$((fails+1)); else echo "ok - $1"; fi; }

export HIMMEL_SUBAGENT_STATE_DIR="$W/state" CLAUDE_CONFIG_DIR="$W/cfg" HANDOVER_DIR="$W/handover-root" XDG_RUNTIME_DIR="$W/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
STATE="$HIMMEL_SUBAGENT_STATE_DIR"
POISON="$STATE.poison"
KMAX="2.1.341"

SID="11111111-2222-3333-4444-555555555555"
PROJ="$W/cfg/projects/-fake-project"
PARENT="$PROJ/$SID.jsonl"
SUB="$PROJ/$SID/subagents"
REC="$STATE/$SID.jsonl"

reset_session() {
    rm -rf "$W/cfg"; mkdir -p "$SUB"
    printf '{"type":"user","timestamp":"2026-10-09T00:00:00.000Z","sessionId":"%s","version":"%s","message":{"content":"go"}}\n' "$SID" "$KMAX" > "$PARENT"
}
launch() {
    printf '{"agentType":"console-judge","description":"Judge j%s","toolUseId":"%s","requestShape":"%s"}\n' "$1" "$2" "$3" > "$SUB/agent-$1.meta.json"
    printf '{"type":"assistant","timestamp":"%s"}\n' "$4" >> "$SUB/agent-$1.jsonl"
}
child_runs() { printf '{"type":"assistant","timestamp":"%s"}\n' "$2" >> "$SUB/agent-$1.jsonl"; }
notify() {
    jq -nc --arg v "$KMAX" --arg a "$1" --arg t "$2" --arg ts "$3" --arg s "$SID" '{type:"queue-operation",operation:"enqueue",version:$v,timestamp:$ts,sessionId:$s,
        content:("<task-notification>\n<task-id>" + $a + "</task-id>\n<tool-use-id>" + $t + "</tool-use-id>\n<status>completed</status>\n</task-notification>")}' >> "$PARENT"
}
fg_result() {
    jq -nc --arg v "$KMAX" --arg t "$1" --arg ts "$2" '{type:"user",version:$v,timestamp:$ts,message:{content:[{type:"tool_result",tool_use_id:$t,content:"done"}]}}' >> "$PARENT"
}
detect() { CLAUDE_CONFIG_DIR="$W/cfg" bash "$LS" "$@"; }

reset_session
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: no children -> rc 0" "$rc" "0"
contains "detector: no children -> count 0" "$out" "live-subagents=0"
contains "detector: a session with no record says the fallback answered" "$out" "live-subagents-source=fallback"

launch a1 toolu_A1 background 2026-10-09T00:01:00.000Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: launched, no completion notice -> rc 1" "$rc" "1"
contains "detector: names the live child" "$out" "LIVE-SUBAGENT a1 console-judge Judge ja1"

notify a1 toolu_A1 2026-10-09T00:01:00.010Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: completion enqueued (never delivered) -> rc 0" "$rc" "0"

child_runs a1 2026-10-09T00:05:00.000Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: resumed after its notice -> rc 1" "$rc" "1"
notify a1 toolu_RESUME_SENDMESSAGE 2026-10-09T00:05:00.020Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: resumed child's notice (SendMessage tool-use-id, same task-id) -> rc 0" "$rc" "0"

launch f1 toolu_F1 foreground 2026-10-09T00:06:00.000Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: foreground child without its tool_result -> rc 1" "$rc" "1"
fg_result toolu_F1 2026-10-09T00:06:00.050Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "detector: foreground child with its tool_result -> rc 0" "$rc" "0"

rc=0; detect --session not-a-uuid >/dev/null 2>&1 || rc=$?
check "detector: unusable session id -> rc 2 (cannot decide)" "$rc" "2"
rc=0; detect --session "11111111-2222-3333-4444-55555555/../" >/dev/null 2>&1 || rc=$?
check "detector: a uuid-shaped id with a path separator -> rc 2" "$rc" "2"
rc=0; detect --session 99999999-2222-3333-4444-555555555555 >/dev/null 2>&1 || rc=$?
check "detector: no parent transcript -> rc 2 (cannot decide)" "$rc" "2"
printf 'not json\n' > "$SUB/agent-bad.meta.json"
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "detector: unreadable registry entry -> rc 2 (cannot decide)" "$rc" "2"
rm -f "$SUB/agent-bad.meta.json"
rc=0; out=$(CLAUDE_CODE_SESSION_ID="$SID" detect 2>&1) || rc=$?
check "detector: defaults to \$CLAUDE_CODE_SESSION_ID" "$rc" "0"
rc=0; timeout 10 env CLAUDE_CONFIG_DIR="$W/cfg" bash "$LS" --session >/dev/null 2>&1 || rc=$?
check "detector: --session with no value -> rc 2 (no loop)" "$rc" "2"
printf 'not json\n' >> "$SUB/agent-a1.jsonl"
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "detector: unparseable child transcript -> rc 2 (cannot decide)" "$rc" "2"
reset_session
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$SUB"
    rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
    chmod 755 "$SUB"
    check "detector: unlistable subagents/ registry -> rc 2 (cannot decide)" "$rc" "2"
fi

handback() {
    jq -nc --arg v "$KMAX" --arg a "$1" --arg ts "$2" --arg s "$SID" --arg q "${3:-}" '{type:"queue-operation",operation:"enqueue",version:$v,timestamp:$ts,sessionId:$s,
        content:("<agent-message from=\"" + $a + "\">\n[Subagent hand-back] The text below is the final report of a subagent" + $q)}' >> "$PARENT"
}
send_use() {
    jq -nc --arg v "$KMAX" --arg t "$1" --arg to "$2" --arg ts "$3" --arg m "${4:-go on}" '{type:"assistant",version:$v,timestamp:$ts,message:{content:[{type:"tool_use",id:$t,name:"SendMessage",input:{to:$to,message:$m}}]}}' >> "$PARENT"
}
INLINE='Resumed agent. Its final report follows this JSON, framed by the harness.'
QUEUED='Message queued for delivery to the agent at its next tool round.'
NONINLINE='Resuming agent. Its final report is not in this message.'
send_result() {
    jq -nc --arg v "$KMAX" --arg t "$1" --arg ts "$2" --arg m "$3" '{type:"user",version:$v,timestamp:$ts,message:{content:[{type:"tool_result",tool_use_id:$t,
        content:[{type:"text",text:({success:true,message:$m}|tojson)}]}]}}' >> "$PARENT"
}
agentmsg() {
    jq -nc --arg v "$KMAX" --arg a "$1" --arg ts "$2" --arg s "$SID" '{type:"queue-operation",operation:"enqueue",version:$v,timestamp:$ts,sessionId:$s,
        content:("<agent-message from=\"" + $a + "\">\nstill working, one question")}' >> "$PARENT"
}
reset_session
launch rb1 toolu_RB1 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB1 2026-11-04T22:02:48.000Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: first run closed by its toolUseId result -> rc 0" "$rc" "0"
send_use toolu_SM1 rb1 2026-11-04T22:09:47.054Z
child_runs rb1 2026-11-04T22:09:50.000Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: running again (newest own record after every completion) -> rc 1" "$rc" "1"
contains "resumed fg: names the running child" "$out" "LIVE-SUBAGENT rb1"
handback rb1 2026-11-04T22:10:03.034Z
child_runs rb1 2026-11-04T22:10:03.125Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: hand-back older than the child's last record, no result yet -> rc 1" "$rc" "1"
send_result toolu_SM1 2026-11-04T22:10:03.231Z "$INLINE"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: RB shape (hand-back + SendMessage tool_result, no task-notification) -> rc 0" "$rc" "0"
contains "resumed fg: RB shape -> count 0" "$out" "live-subagents=0"

reset_session
launch rb2 toolu_RB2 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB2 2026-11-04T22:02:48.000Z
child_runs rb2 2026-11-04T22:10:03.000Z
handback rb2 2026-11-04T22:10:03.100Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: hand-back newer than the child's last record -> rc 0" "$rc" "0"

reset_session
launch rb3 toolu_RB3 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB3 2026-11-04T22:02:48.000Z
send_use toolu_SM3 rb3 2026-11-04T22:09:47.054Z
child_runs rb3 2026-11-04T22:10:03.125Z
handback other 2026-11-04T22:10:03.200Z " ... it quotes rb3 ..."
send_use toolu_SM4 other 2026-11-04T22:10:03.210Z "tell rb3 to stop"
send_result toolu_SM4 2026-11-04T22:10:03.231Z "$INLINE (for rb3)"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: another agent's hand-back and SendMessage result do not clear it -> rc 1" "$rc" "1"
contains "resumed fg: control still names the child" "$out" "LIVE-SUBAGENT rb3"
child_runs rb3 2026-11-04T22:11:00.000Z
handback rb3 2026-11-04T22:10:03.300Z
send_result toolu_SM3 2026-11-04T22:10:03.400Z "$INLINE"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: own record newer than hand-back and result (running) -> rc 1" "$rc" "1"

reset_session
launch bg1 toolu_BG1 background 2026-11-04T22:00:00.000Z
send_use toolu_SMB bg1 2026-11-04T22:09:47.054Z
child_runs bg1 2026-11-04T22:10:00.000Z
send_result toolu_SMB 2026-11-04T22:10:03.231Z "$INLINE"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "background child: SendMessage tool_result newer than its last record does not clear it -> rc 1" "$rc" "1"

reset_session
launch rb4 toolu_RB4 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB4 2026-11-04T22:02:48.000Z
send_use toolu_SM5 rb4 2026-11-04T22:09:47.054Z
child_runs rb4 2026-11-04T22:10:00.000Z
send_result toolu_SM5 2026-11-04T22:10:03.231Z "$QUEUED"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "foreground-shape child: queued send result newer than its last record -> rc 1" "$rc" "1"
contains "foreground-shape child: queued send -> still named live" "$out" "LIVE-SUBAGENT rb4"
reset_session
launch rb5 toolu_RB5 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB5 2026-11-04T22:02:48.000Z
send_use toolu_SM6 rb5 2026-11-04T22:09:47.054Z
child_runs rb5 2026-11-04T22:10:00.000Z
send_result toolu_SM6 2026-11-04T22:10:03.231Z "$NONINLINE"
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "foreground-shape child: non-inline resume result newer than its last record -> rc 1" "$rc" "1"

reset_session
launch rb6 toolu_RB6 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB6 2026-11-04T22:02:48.000Z
child_runs rb6 2026-11-04T22:10:00.000Z
agentmsg rb6 2026-11-04T22:10:03.100Z
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "resumed fg: an agent-message without the hand-back marker newer than its last record -> rc 1" "$rc" "1"
reset_session

ROOT="$W/handover-root"
mkdir -p "$ROOT/u/b"
DOC="$ROOT/u/b/HIMMEL-nextleg-2026-10-09A-demo-chief.md"
printf '# A chief\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - chief up\n' > "$DOC"
acq=$(HANDOVER_DIR="$ROOT" bash "$QL" acquire "$DOC" lsa-test-chief 2>&1)
TOKEN=$(printf '%s\n' "$acq" | sed -n "s/^release-token: \`\(.*\)\`\$/\\1/p")
check "wrap fixture: lock acquired" "$([ -n "$TOKEN" ] && echo yes)" "yes"

printf '#!/usr/bin/env bash\nexit 0\n' > "$W/subtree-ok.sh"
export WRAP_SUBTREE_CHECK_BIN="$W/subtree-ok.sh"

reset_session
launch j1 toolu_J1 background 2026-10-09T01:00:00.000Z
wrap() {
    HANDOVER_DIR="$ROOT" CLAUDE_CONFIG_DIR="$W/cfg" CLAUDE_CODE_SESSION_ID="$SID" WORKER_SESSION_JIRA_STATUS=0 \
        bash "$CHIEF" wrap "$@"
}
rc=0; out=$(wrap "$DOC" "$TOKEN" "handed to B" 2>&1) || rc=$?
check "wrap: live subagent -> refused rc 4" "$rc" "4"
contains "wrap: names the live child" "$out" "LIVE-SUBAGENT j1"
check "wrap: refused -> no WRAPPED written" "$(grep -c WRAPPED "$DOC")" "0"
rc=0; HANDOVER_DIR="$ROOT" bash "$QL" status "$DOC" >/dev/null 2>&1 || rc=$?
check "wrap: refused -> lock still held" "$([ "$rc" -ne 0 ] && echo held)" "held"

rc=0; out=$(HANDOVER_DIR="$ROOT" CLAUDE_CONFIG_DIR="$W/cfg" WORKER_SESSION_JIRA_STATUS=0 env -u CLAUDE_CODE_SESSION_ID bash "$CHIEF" wrap "$DOC" "$TOKEN" "x" 2>&1) || rc=$?
check "wrap: no session id (cannot prove idle) -> refused rc 4" "$rc" "4"

notify j1 toolu_J1 2026-10-09T01:00:00.010Z
rc=0; out=$(wrap "$DOC" "not-the-token" "handed to B" 2>&1) || rc=$?
check "wrap: wrong release token -> refused" "$([ "$rc" -ne 0 ] && echo refused)" "refused"
check "wrap: wrong token -> no WRAPPED written" "$(grep -c WRAPPED "$DOC")" "0"
rc=0; HANDOVER_DIR="$ROOT" bash "$QL" status "$DOC" >/dev/null 2>&1 || rc=$?
check "wrap: wrong token -> lock still held" "$([ "$rc" -ne 0 ] && echo held)" "held"
chmod 444 "$DOC"
if [ "$(id -u)" -ne 0 ]; then
    rc=0; out=$(wrap "$DOC" "$TOKEN" "handed to B" 2>&1) || rc=$?
    check "wrap: append fails -> refused" "$([ "$rc" -ne 0 ] && echo refused)" "refused"
    rc=0; HANDOVER_DIR="$ROOT" bash "$QL" status "$DOC" >/dev/null 2>&1 || rc=$?
    check "wrap: append fails -> lock still held" "$([ "$rc" -ne 0 ] && echo held)" "held"
fi
chmod 644 "$DOC"
rc=0; out=$(wrap "$DOC" "$TOKEN" "handed to B" 2>&1) || rc=$?
check "wrap: child stopped -> rc 0" "$rc" "0"
check "wrap: WRAPPED is the last bullet" "$(grep '^- ' "$DOC" | tail -n 1 | sed -E 's/^- [0-9:]+ ([A-Z]+).*/\1/')" "WRAPPED"
rc=0; HANDOVER_DIR="$ROOT" bash "$QL" status "$DOC" >/dev/null 2>&1 || rc=$?
check "wrap: lock released" "$rc" "0"

rc=0; wrap "$DOC" >/dev/null 2>&1 || rc=$?
check "wrap: usage (missing token) -> rc 1" "$rc" "1"

DOC2="$ROOT/u/b/HIMMEL-nextleg-2026-10-09B-demo-chief.md"
printf '# A chief\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - chief up\n' > "$DOC2"
acq=$(HANDOVER_DIR="$ROOT" bash "$QL" acquire "$DOC2" lsa-test-chief2 2>&1)
TOKEN2=$(printf '%s\n' "$acq" | sed -n "s/^release-token: \`\(.*\)\`\$/\\1/p")
reset_session
launch rb1 toolu_RB1 foreground 2026-11-04T22:00:00.000Z
fg_result toolu_RB1 2026-11-04T22:02:48.000Z
send_use toolu_SM1 rb1 2026-11-04T22:09:47.054Z
handback rb1 2026-11-04T22:10:03.034Z
child_runs rb1 2026-11-04T22:10:03.125Z
send_result toolu_SM1 2026-11-04T22:10:03.231Z "$INLINE"
rc=0; out=$(wrap "$DOC2" "$TOKEN2" "handed to B" 2>&1) || rc=$?
check "wrap: resumed foreground child that handed back (RB shape) -> rc 0" "$rc" "0"

HOOK_SRC="$HERE/../../hooks/record-subagent-state.sh"
cat > "$W/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$W/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$W/lang-probe.sh" LANG_SEEN="$W/lang-seen" \
        bash "$HOOK_SRC" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$W/lang-seen")|"
done
check "14303 record-subagent-state starts with a language" "$lang_seen" 'C|en_US.UTF-8|unset|'
FIXPROJ="$W/fixproj"
FIXHOOK="$FIXPROJ/scripts/hooks/record-subagent-state.sh"
hash_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}
make_fixproj() {
    rm -rf "$FIXPROJ"; mkdir -p "$FIXPROJ/.claude" "$FIXPROJ/scripts/hooks"
    cp "$HOOK_SRC" "$FIXHOOK" 2>/dev/null
    jq -n --arg c 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/record-subagent-state.sh"; exit 0' '
        def e($m): [({hooks:[{type:"command",command:$c,timeout:10}]} + (if $m then {matcher:$m} else {} end))];
        {hooks:{SessionStart:e(null),PreToolUse:e("Agent"),PostToolUse:e("Agent"),PostToolUseFailure:e("Agent"),
                SubagentStart:e(null),SubagentStop:e(null),Stop:e(null)}}' > "$FIXPROJ/.claude/settings.json"
    RH="$(hash_of "$FIXHOOK" 2>/dev/null)"
}
reset_record() { chmod -R u+rwx "$STATE" "$POISON" 2>/dev/null; rm -rf "$STATE" "$POISON"; mkdir -p "$STATE"; }
rec_line() {
    local x="${3:-}"; [ -n "$x" ] || x='{}'
    jq -nc --arg ev "$1" --arg k "$2" --argjson x "$x" \
        '{v:1,ts:"2026-11-28T12:00:00.000Z",ev:$ev,key:$k,type:"judge-ro",desc:"Judge q1",src:"test",proc:"4000@50000"} + $x' >> "$REC"
}
session_line() {
    jq -nc --arg src "${1:-SessionStart:startup}" --arg cwd "$FIXPROJ" --arg rh "${2-$RH}" \
        '{v:1,ts:"2026-11-28T12:00:00.000Z",ev:"session",key:"",type:"",desc:"",src:$src,proc:"4000@50000",cwd:$cwd,rh:$rh}' >> "$REC"
}

FAKEPROC="$W/fakeproc"; UPTIME="$W/uptime"; PS_TABLE="$W/ps-table"; PS_STUB="$W/bin/ps-stub"
mkdir -p "$W/bin"
cat > "$PS_STUB" <<'STUB'
#!/usr/bin/env bash
fmt="" pid=""
while [ "$#" -gt 0 ]; do
    case "$1" in -o) fmt="$2"; shift 2 ;; -p) pid="$2"; shift 2 ;; *) shift ;; esac
done
[ -n "${RECORD_TEST_PS_FAIL:-}" ] && exit 1
[ -n "${RECORD_TEST_PS_BUMP:-}" ] && printf '%s 0.00\n' "$RECORD_TEST_PS_BUMP" > "$RECORD_SUBAGENT_UPTIME"
[ -n "${RECORD_TEST_PS_SLEEP:-}" ] && sleep "$RECORD_TEST_PS_SLEEP"
line=$(awk -v p="$pid" '$1 == p' "$RECORD_TEST_PS_TABLE")
[ -n "$line" ] || line=$(awk '$1 == "*"' "$RECORD_TEST_PS_TABLE")
[ -n "$line" ] || exit 1
set -f; set -- $line
case "$fmt" in
    ppid=,comm=) echo "  $2 $3" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$PS_STUB"
mkstat() {
    mkdir -p "$FAKEPROC/$1"
    printf '%s (%s) S %s 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 %s 0 0\n' "$1" "$2" "$3" "$4" > "$FAKEPROC/$1/stat"
}
as_proc() {
    case "$1" in
        P) printf '* 4001 node\n4001 4000 sh\n4000 1 claude\n1 0 systemd\n' > "$PS_TABLE" ;;
        Q) printf '* 5001 node\n5001 5000 sh\n5000 1 2.1.332\n1 0 systemd\n' > "$PS_TABLE" ;;
        none) printf '* 1 bash\n1 0 systemd\n' > "$PS_TABLE" ;;
        bg) printf '* 6001 node\n6001 6000 sh\n6000 5999 claude.exe\n5999 5998 claude.exe\n5998 1 claude.exe\n1 0 systemd\n' > "$PS_TABLE" ;;
        under) printf '* 7001 node\n7001 7000 sh\n7000 6999 claude\n6999 1 claude.exe\n1 0 systemd\n' > "$PS_TABLE" ;;
    esac
}
printf '* 5001 node\n5001 5000 sh\n5000 1 2.1.332\n1 0 systemd\n' > "$W/ps-q"
reset_procs() {
    rm -rf "$FAKEPROC"; mkdir -p "$FAKEPROC"
    mkstat 4000 claude 1 50000; mkstat 4001 sh 4000 100000
    mkstat 5000 2.1.332 1 60000; mkstat 5001 sh 5000 100000
    mkstat 5998 claude.exe 1 10000; mkstat 5999 claude.exe 5998 20000
    mkstat 6000 claude.exe 5999 70000; mkstat 6001 sh 6000 100000
    mkstat 6999 claude.exe 1 30000; mkstat 7000 claude 6999 80000; mkstat 7001 sh 7000 100000
    printf '1000.50 0.00\n' > "$UPTIME"
    as_proc P
}
feed() {
    local p="$1"; shift
    printf '%s' "$p" | env CLAUDE_PROJECT_DIR="$FIXPROJ" RECORD_SUBAGENT_PS="$PS_STUB" RECORD_SUBAGENT_PROC_ROOT="$FAKEPROC" \
        RECORD_SUBAGENT_UPTIME="$UPTIME" RECORD_TEST_PS_TABLE="$PS_TABLE" "$@" bash "$FIXHOOK"
}
p_session() { jq -nc --arg s "$SID" --arg src "${1:-startup}" '{hook_event_name:"SessionStart",session_id:$s,source:$src,cwd:"/x"}'; }
p_sstart()  { jq -nc --arg s "$SID" --arg a "$1" '{hook_event_name:"SubagentStart",session_id:$s,agent_id:$a,agent_type:"judge-ro"}'; }
p_sstop()   { jq -nc --arg s "$SID" --arg a "$1" '{hook_event_name:"SubagentStop",session_id:$s,agent_id:$a,agent_type:"judge-ro",stop_hook_active:false,background_tasks:[]}'; }
p_pre()     { jq -nc --arg s "$SID" --arg t "$1" --arg in "${2:-}" '{hook_event_name:"PreToolUse",session_id:$s,tool_name:"Agent",tool_use_id:$t,
                  tool_input:{subagent_type:"judge-ro",description:"Judge q1",prompt:"p"}} + (if $in == "" then {} else {agent_id:$in} end)'; }
p_post()    { jq -nc --arg s "$SID" --arg t "$1" --arg st "$2" --arg a "${3:-}" '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Agent",tool_use_id:$t,
                  tool_input:{subagent_type:"judge-ro",description:"Judge q1"},tool_response:({status:$st} + (if $a == "" then {} else {agentId:$a} end))}'; }
p_fail()    { jq -nc --arg s "$SID" --arg t "$1" '{hook_event_name:"PostToolUseFailure",session_id:$s,tool_name:"Agent",tool_use_id:$t,error:"x"}'; }
p_stop()    { jq -nc --arg s "$SID" --argjson b "$1" '{hook_event_name:"Stop",session_id:$s,stop_hook_active:false,background_tasks:$b}'; }
last_line() { tail -n 1 "$REC" 2>/dev/null; }
lines() { if [ -f "$REC" ]; then wc -l < "$REC" | tr -d ' '; else echo 0; fi; }
read_rec() { detect --session "$SID"; }
start_X() {
    reset_record; reset_procs; make_fixproj
    feed "$(p_session startup)"
    feed "$(p_sstart agent-X)"
}

reset_session
make_fixproj

if [ "$(id -u)" -ne 0 ]; then
    reset_record
    launch r1live toolu_R1 background 2026-11-28T12:00:00.000Z
    session_line; rec_line open agent:X; rec_line close agent:X '{"why":"stopped"}'
    chmod 000 "$PARENT" "$SUB"
    rc=0; out=$(read_rec 2>&1) || rc=$?
    chmod 755 "$SUB"; chmod 644 "$PARENT"
    check "R1: complete record beside an unreadable live-looking transcript -> rc 0" "$rc" "0"
    contains "R1: count 0" "$out" "live-subagents=0"
    contains "R1: source is the record" "$out" "live-subagents-source=record"
fi

reset_record; reset_session
printf '{"type":"assistant","timestamp":"2026-11-28T12:00:01.000Z","version":"2.1.999","message":{"content":[]}}\nnot json\n' > "$PARENT"
DOC3="$ROOT/u/b/HIMMEL-nextleg-2026-11-28C-demo-chief.md"
printf '# A chief\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - chief up\n' > "$DOC3"
acq=$(HANDOVER_DIR="$ROOT" bash "$QL" acquire "$DOC3" lsa-test-chief3 2>&1)
TOKEN3=$(printf '%s\n' "$acq" | sed -n "s/^release-token: \`\(.*\)\`\$/\\1/p")
rc=0; out=$(wrap "$DOC3" "$TOKEN3" "handed to C" 2>&1) || rc=$?
check "R2: chief.sh wrap on a transcript that cannot be decided -> rc 4" "$rc" "4"
contains "R2: wrap prints the refusal" "$out" "console: wrap refused: cannot prove this session has no live subagents (above) - run it from the console's own session"
contains "R2: wrap shows the reader's reason" "$out" "holds no turn or a line of an unknown form - cannot decide"
check "R2: refused -> no WRAPPED written" "$(grep -c WRAPPED "$DOC3")" "0"
rc=0; HANDOVER_DIR="$ROOT" bash "$QL" status "$DOC3" >/dev/null 2>&1 || rc=$?
check "R2: refused -> lock still held" "$([ "$rc" -ne 0 ] && echo held)" "held"

reset_session
reset_record; session_line SessionStart:compact; rec_line open agent:X; rec_line close agent:X '{"why":"stopped"}'
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R2e: a record that starts at a compact is incomplete -> the transcript decides -> rc 0" "$rc" "0"
contains "R2e: the fallback answered" "$out" "live-subagents-source=fallback"
reset_record; rec_line open agent:X; rec_line close agent:X '{"why":"stopped"}'
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R2f: a record that starts with an open is incomplete -> the transcript decides -> rc 0" "$rc" "0"
contains "R2f: the fallback answered" "$out" "live-subagents-source=fallback"

call() {
    jq -nc --arg v "$KMAX" --arg t "$1" --arg ts "$2" --arg n "${3:-Agent}" --argjson x "${4:-null}" '{type:"assistant",version:$v,timestamp:$ts,
        message:{content:[{type:"tool_use",id:$t,name:$n,input:{}}]}} + ($x // {})' >> "$PARENT"
}
call_result() {
    jq -nc --arg v "$KMAX" --arg t "$1" --arg ts "$2" --argjson e "$3" --argjson r "$4" --arg c "${5:-text}" '{type:"user",version:$v,timestamp:$ts,toolUseResult:$r,
        message:{content:[{type:"tool_result",tool_use_id:$t,is_error:$e,content:$c}]}}' >> "$PARENT"
}
undecided() {
    rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
    check "$1 -> rc 2" "$rc" "2"
    contains "$1: says why" "$out" "$2"
    not_contains "$1: gives no count" "$out" "live-subagents="
}
finished_pair() {
    reset_session
    call toolu_B1 2026-12-31T10:00:00.000Z; launch b1 toolu_B1 background 2026-12-31T10:01:00.000Z
    call_result toolu_B1 2026-12-31T10:00:01.000Z false '{"isAsync":true,"agentId":"b1"}'
    notify b1 toolu_B1 2026-12-31T10:01:00.010Z
    call toolu_G1 2026-12-31T10:02:00.000Z; launch g1 toolu_G1 foreground 2026-12-31T10:03:00.000Z
    call_result toolu_G1 2026-12-31T10:03:00.010Z false '{"status":"completed","agentId":"g1"}'
}
reset_record
for KMAX in 2.1.999 4.0.0 not-a-version; do
    finished_pair
    rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
    check "version $KMAX, every helper finished -> rc 0" "$rc" "0"
    contains "version $KMAX, every helper finished -> count 0" "$out" "live-subagents=0"
    child_runs b1 2026-12-31T10:05:00.000Z
    rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
    check "version $KMAX, one helper runs again -> rc 1" "$rc" "1"
    contains "version $KMAX, names the running helper" "$out" "LIVE-SUBAGENT b1 console-judge Judge jb1"
    contains "version $KMAX, counts only the running helper" "$out" "live-subagents=1"
    rc=0; out=$(wrap "$DOC3" "$TOKEN3" "handed to C" 2>&1) || rc=$?
    check "version $KMAX, wrap with a running helper -> rc 4" "$rc" "4"
    check "version $KMAX, wrap refused -> no WRAPPED written" "$(grep -c WRAPPED "$DOC3")" "0"
done
KMAX=2.1.999
finished_pair
rc=0; out=$(wrap "$DOC3" "$TOKEN3" "handed to C" 2>&1) || rc=$?
check "newer version, every helper finished: the wrap goes on -> rc 0" "$rc" "0"
check "newer version, every helper finished: WRAPPED is written" "$(grep -c WRAPPED "$DOC3")" "1"

finished_pair; rm "$SUB/agent-b1.meta.json" "$SUB/agent-b1.jsonl"
undecided "a started helper has no entry" "the Agent call toolu_B1 of session $SID has no entry"
finished_pair; rm -r "$SUB"
undecided "started helpers and no subagents folder" "of session $SID has no entry"
finished_pair; rm "$SUB/agent-b1.meta.json"; sed -i.bak '/toolu_B1/d' "$PARENT"
undecided "a helper's transcript without an entry" "agent-b1.jsonl has no registry entry"
finished_pair; call toolu_Q1 2026-12-31T10:06:00.000Z
undecided "a start that has no result and no entry yet" "the Agent call toolu_Q1"
finished_pair; call toolu_Q2 2026-12-31T10:06:00.000Z Helper; call_result toolu_Q2 2026-12-31T10:06:01.000Z false '{"agentId":"q2"}'
undecided "a start by a tool of another name" "the Agent call toolu_Q2"
finished_pair; printf '{"agentType":"t","description":"d","toolUseId":"toolu_B1"}\n' > "$SUB/agent-b1.meta.json"
undecided "an entry without a request shape" "has the unknown request shape '-'"
finished_pair; printf '{"agentType":"t","description":"d","toolUseId":"toolu_B1","requestShape":"elsewhere"}\n' > "$SUB/agent-b1.meta.json"
undecided "an entry with an unknown request shape" "has the unknown request shape 'elsewhere'"
finished_pair; printf '{"agentType":"t","description":"d","requestShape":"background"}\n' > "$SUB/agent-b2.meta.json"
undecided "an entry that names no call" "names no toolUseId"
finished_pair; printf '{"type":"assistant"}\n' > "$SUB/agent-b1.jsonl"
undecided "a helper's transcript that names no time" "names no time"
finished_pair; printf '["another form"]\n' >> "$PARENT"
undecided "a session line of another form" "a line of an unknown form"
finished_pair; printf '{"type":"assistant","timestamp":"2026-12-31T10:06:00.000Z","message":{"content":{"calls":[]}}}\n' >> "$PARENT"
undecided "an assistant turn of another form" "a line of an unknown form"
finished_pair; printf '{"timestamp":"2026-12-31T10:06:00.000Z","message":{"content":[]}}\n' >> "$PARENT"
undecided "a session line without a type" "a line of an unknown form"
finished_pair; rm "$SUB/agent-b1.jsonl"
undecided "an entry without the helper's transcript" "has no child transcript"
reset_session; printf '{"type":"mode","timestamp":"2026-12-31T10:00:00.000Z"}\n' > "$PARENT"
undecided "a session transcript without a turn" "holds no turn"

finished_pair; call toolu_E1 2026-12-31T10:06:00.000Z; call_result toolu_E1 2026-12-31T10:06:01.000Z true '"Error: refused"'
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "a start that ended in an error needs no entry -> rc 0" "$rc" "0"
finished_pair; call toolu_C1 2026-12-31T09:00:00.000Z Agent '{"forkedFrom":{"sessionId":"99999999-2222-3333-4444-555555555555"}}'
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "a start copied from the session this one continues needs no entry -> rc 0" "$rc" "0"
call_result toolu_C2 2026-12-31T10:06:00.000Z false '{"success":true,"resumedAgentId":"c1"}'
undecided "a copied helper that this session resumed, without an entry" "the SendMessage call c1"
finished_pair; send_use toolu_G2 g1 2026-12-31T10:03:59.000Z
call_result toolu_G2 2026-12-31T10:04:00.000Z false '{"success":true,"message":"Resuming agent g1","resumedAgentId":"g1"}' '{"success":true,"message":"Resuming agent g1","note":"Resumed agent. Its final report follows"}'
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "a resumed foreground helper whose result only quotes the final-report line -> rc 1" "$rc" "1"
contains "a resumed foreground helper whose result only quotes the final-report line is named" "$out" "LIVE-SUBAGENT g1"
finished_pair; call_result toolu_B2 2026-12-31T10:04:00.000Z false '{"success":true,"message":"Resuming agent b1","resumedAgentId":"b1"}'
rc=0; out=$(detect --session "$SID" 2>&1) || rc=$?
check "a resumed helper that has not written a line yet -> rc 1" "$rc" "1"
contains "a resumed helper that has not written a line yet is named" "$out" "LIVE-SUBAGENT b1"
child_runs b1 2026-12-31T10:05:00.000Z; notify b1 toolu_B2 2026-12-31T10:05:00.010Z
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "a resumed helper with its entry, finished again -> rc 0" "$rc" "0"
finished_pair; call toolu_W1 2026-12-31T10:06:00.000Z Workflow; call_result toolu_W1 2026-12-31T10:06:01.000Z false '{"status":"async_launched","taskId":"w1"}'
undecided "a workflow without its completion notice" "the Workflow call toolu_W1"
jq -nc '{type:"queue-operation",operation:"enqueue",timestamp:"2026-12-31T10:06:30.000Z",content:"see <tool-use-id>toolu_W1</tool-use-id> <status>completed</status>"}' >> "$PARENT"
undecided "a workflow whose id is only quoted" "the Workflow call toolu_W1"
notify w9 toolu_W1 2026-12-31T10:06:40.000Z
undecided "a workflow notice of another task" "the Workflow call toolu_W1"
notify w1 toolu_W1 2026-12-31T10:07:00.000Z
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "a workflow with its completion notice -> rc 0" "$rc" "0"
finished_pair; call toolu_W2 2026-12-31T10:06:00.000Z Workflow; notify w2 toolu_W2 2026-12-31T10:06:00.500Z
call_result toolu_W2 2026-12-31T10:06:01.000Z false '{"status":"async_launched","taskId":"w2"}'
rc=0; detect --session "$SID" >/dev/null 2>&1 || rc=$?
check "a workflow whose notice stands before its start result -> rc 0" "$rc" "0"
KMAX=2.1.341

reset_session; reset_record; make_fixproj
session_line; rec_line open agent:X '{"v":2}'
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R4: a v2 line -> rc 2" "$rc" "2"
contains "R4: names the line" "$out" "live-subagents: unknown - subagent record $REC line 2 is not a v1 record - cannot decide"
reset_record; session_line; rec_line open agent:X; printf '{"v":1,"ev":"close","key":"agent:X"' >> "$REC"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R4b: a newline-less cut-off last line is ignored -> X still open -> rc 1" "$rc" "1"
contains "R4b: names X" "$out" "LIVE-SUBAGENT X judge-ro Judge q1"
contains "R4b: from the record" "$out" "live-subagents-source=record"

reset_session
start_X
rec_has() { if [ -f "$REC" ] && jq -e "$1" "$REC" >/dev/null 2>&1; then echo yes; else echo no; fi; }
check "R3: the hook writes the session line first, from startup, with cwd and rh" \
    "$(head -n 1 "$REC" 2>/dev/null | jq -r --arg c "$FIXPROJ" --arg rh "$RH" 'select(.v == 1 and .ev == "session" and .src == "SessionStart:startup" and .cwd == $c and .rh == $rh and .proc == "4000@50000") | "ok"' 2>/dev/null)" "ok"
check "R3: SubagentStart opens agent:X (agent- stripped) under P" \
    "$(last_line | jq -r 'select(.ev == "open" and .key == "agent:X" and .type == "judge-ro" and .src == "SubagentStart" and .proc == "4000@50000") | "ok"' 2>/dev/null)" "ok"
rec_line open agent:OLD '{"ts":"2026-10-29T12:00:00.000Z"}'
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3a: open with no stop -> rc 1" "$rc" "1"
contains "R3a: names X" "$out" "LIVE-SUBAGENT X judge-ro"
contains "R3a: a 30-day-old open still counts" "$out" "LIVE-SUBAGENT OLD"
contains "R3a: source record" "$out" "live-subagents-source=record"
contains "R3a: the turn-end line" "$out" "live-subagents: a child that ended without a stop record clears when this session's turn ends"
start_X
feed "$(p_stop '[{"id":"b1","type":"subagent","status":"running"}]')"
check "R3b: the Stop wrote sweep call:* turn-ended, held subagent" \
    "$(last_line | jq -r 'select(.ev == "sweep" and .key == "call:*" and .why == "turn-ended" and .held == ["subagent"] and .src == "Stop") | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3b: still live" "$rc" "1"
contains "R3b: the turn-end line names the held label" "$out" " while no subagent task is listed"
for lbl in teammate quux; do
    start_X
    feed "$(p_stop "[{\"id\":\"b1\",\"type\":\"$lbl\"}]")"
    rc=0; out=$(read_rec 2>&1) || rc=$?
    check "R3c: a $lbl task holds -> still live" "$rc" "1"
done
start_X
feed "$(p_stop '[{"id":"s1","type":"shell"},{"id":"m1","type":"monitor"}]')"
check "R3d: last line is sweep * no-agent-task" \
    "$(last_line | jq -r 'select(.ev == "sweep" and .key == "*" and .why == "no-agent-task") | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3d: shell and monitor only -> none -> rc 0" "$rc" "0"
contains "R3d: count 0" "$out" "live-subagents=0"
start_X
feed "$(p_stop '[]')"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3d: empty background_tasks -> none -> rc 0" "$rc" "0"
start_X
feed "$(p_stop '[]')" RECORD_TEST_PS_TABLE="$W/ps-q"
check "R3e: the Q sweep names no dead process" "$(last_line | jq -r 'select(.ev == "sweep" and .proc == "5000@60000" and .dead == []) | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3e: a Stop from running Q with [] -> X still live" "$rc" "1"
start_X
rm -rf "${FAKEPROC:?}/4000"
feed "$(p_stop '[]')" RECORD_TEST_PS_TABLE="$W/ps-q"
check "R3f: dead names P" "$(last_line | jq -r 'select(.ev == "sweep" and .key == "*" and .dead == ["4000@50000"]) | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3f: P gone, Q all-clear -> none -> rc 0" "$rc" "0"
start_X
mkstat 4000 claude 1 77777
feed "$(p_stop '[]')" RECORD_TEST_PS_TABLE="$W/ps-q"
check "R3f: P's pid alive with another start -> dead" "$(last_line | jq -r 'select(.dead == ["4000@50000"]) | "ok"' 2>/dev/null)" "ok"
start_X
rm -rf "${FAKEPROC:?}/4000"
feed "$(p_stop '[{"id":"b1","type":"subagent"}]')" RECORD_TEST_PS_TABLE="$W/ps-q"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3g: P gone but Q lists a subagent -> X still live" "$rc" "1"
reset_record; reset_procs; make_fixproj
feed "$(p_session startup)"
feed "$(p_pre toolu_H)"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3h: PreToolUse opens call:toolu_H -> rc 1" "$rc" "1"
contains "R3h: names the call" "$out" "LIVE-SUBAGENT toolu_H judge-ro Judge q1"
feed "$(p_fail toolu_H)"
check "R3h: PostToolUseFailure writes close why failed" "$(last_line | jq -r 'select(.ev == "close" and .key == "call:toolu_H" and .why == "failed") | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3h: closed -> rc 0" "$rc" "0"
feed "$(p_pre toolu_F)"; feed "$(p_post toolu_F completed)"
check "R3: a foreground return closes call why returned" "$(last_line | jq -r 'select(.ev == "close" and .key == "call:toolu_F" and .why == "returned" and .src == "PostToolUse:completed") | "ok"' 2>/dev/null)" "ok"
feed "$(p_pre toolu_B)"; feed "$(p_post toolu_B async_launched agent-B1)"
check "R3: a background launch opens agent:B1 first, so no reader sees neither key" "$(tail -n 2 "$REC" | head -n 1 | jq -r 'select(.ev == "open" and .key == "agent:B1" and .src == "PostToolUse:async_launched") | "ok"' 2>/dev/null)" "ok"
check "R3: then closes the call why backgrounded" "$(last_line | jq -r 'select(.ev == "close" and .key == "call:toolu_B" and .why == "backgrounded") | "ok"' 2>/dev/null)" "ok"
n=$(lines); feed "$(p_post toolu_Z weird)"
check "R3: any other status writes nothing" "$(lines)" "$n"
reset_record; reset_procs; make_fixproj
feed "$(p_session startup)"
feed "$(p_sstart agent-X)" TZ=Europe/Berlin LANG=de_DE.UTF-8
feed "$(p_stop '[]')" RECORD_TEST_PS_TABLE="$W/ps-q" TZ=UTC LC_ALL=C
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3i: P written under Berlin/de_DE, Q sweeps under UTC/C -> X still live" "$rc" "1"
start_X
feed "$(p_stop '[]')" RECORD_TEST_PS_FAIL=1
check "R3j: a failing ps -> dead []" "$(last_line | jq -r 'select(.ev == "sweep" and .dead == []) | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3j: failing ps -> X still live" "$rc" "1"
start_X
n=$(lines); feed "$(p_stop '[]')" RECORD_TEST_PS_TABLE="$W/ps-q" RECORD_TEST_PS_BUMP=1004.00
check "R3j: a ps slow past the deadline -> nothing appended" "$(lines)" "$n"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3j: slow ps -> X still live" "$rc" "1"
start_X
feed "$(p_pre toolu_N agent-X)"
check "R3k: the nested call carries in" "$(last_line | jq -r 'select(.ev == "open" and .key == "call:toolu_N" and .in == "X") | "ok"' 2>/dev/null)" "ok"
feed "$(p_stop '[{"id":"b1","type":"subagent"}]')"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3k: N survives P's call sweep while X is open" "$out" "LIVE-SUBAGENT toolu_N"
feed "$(p_sstop agent-X)"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3k: close agent:X closes N too -> rc 0" "$rc" "0"
start_X
feed "$(p_pre toolu_N2 agent-X)"
feed "$(p_stop '[]')"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3k: one all-clear sweep closes X and its nested call together -> rc 0" "$rc" "0"
contains "R3k: and the record answered" "$out" "live-subagents-source=record"
start_X
n=$(lines); feed "$(p_sstart agent-L)" RECORD_TEST_PS_BUMP=1004.00
check "R3l: nothing appended past the deadline" "$(lines)" "$n"
check "R3l: the poison marker exists" "$([ -f "$POISON/$SID" ] && echo yes)" "yes"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3l: poisoned -> rc 2" "$rc" "2"
contains "R3l: says the append failed" "$out" "live-subagents: unknown - an append to the subagent record of session $SID failed ($POISON/$SID) - cannot decide"
if [ "$(id -u)" -ne 0 ]; then
    start_X
    chmod 500 "$STATE"; chmod 400 "$REC"
    feed "$(p_sstart agent-M)" 2>/dev/null
    chmod 700 "$STATE"; chmod 600 "$REC"
    rc=0; out=$(read_rec 2>&1) || rc=$?
    check "R3m: an open that cannot be appended -> rc 2" "$rc" "2"
fi
reset_session
start_X
jq 'del(.hooks.SubagentStop)' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: wiring removed -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
printf '{"disableAllHooks":true}\n' > "$FIXPROJ/.claude/settings.local.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: disableAllHooks in settings.local.json -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
jq '.hooks.PreToolUse[0].matcher = "Bash"' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: the recorder's PreToolUse entry no longer matches Agent -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
jq '.hooks.PreToolUse[0].matcher = "Agent|Bash"' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: a matcher that still matches Agent keeps the record" "$out" "live-subagents-source=record"
start_X
jq '.hooks.SubagentStart[0].matcher = "judge-ro"' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: a SubagentStart entry narrowed to one agent type -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
jq '.hooks.SubagentStart[0].matcher = ".*"' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: a SubagentStart matcher of .* still matches every agent and keeps the record" "$out" "live-subagents-source=record"
start_X
jq '.hooks.SubagentStop[0].matcher = "^(|general-purpose|judge-ro|startup|compact|x)$"' "$FIXPROJ/.claude/settings.json" > "$W/s.json" && mv "$W/s.json" "$FIXPROJ/.claude/settings.json"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3n: a SubagentStop matcher listing some agent types is narrowed -> the fallback answers" "$out" "live-subagents-source=fallback"
reset_record; reset_procs; make_fixproj
feed "$(p_session startup)"
feed "$(p_pre toolu_PF)"
feed "$(p_post toolu_PF async_launched)" 2>/dev/null
check "R3m: a background launch whose agent open cannot be written leaves the call open" \
    "$(jq -r 'select(.key == "call:toolu_PF") | .ev' "$REC" | tr '\n' ' ')" "open "
check "R3m: and marks the session" "$([ -f "$POISON/$SID" ] && echo yes)" "yes"
start_X
feed "$(p_stop '[{"id":"w1","type":"workflow"}]')"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3o: the hint names the workflow" "$out" "live-subagents: a child that ended without a stop record clears when this session's turn ends while no workflow task is listed"
fn_body() { awk '/^poison_dirs\(\) \{/ { on = 1 } on { print } on && /^}/ { exit }' "$1" 2>/dev/null; }
W_FN="$(fn_body "$HOOK_SRC")"; R_FN="$(fn_body "$LS")"
check "R3t: the writer's poison_dirs is present" "$(printf '%s' "$W_FN" | head -n 1)" "poison_dirs() {"
check "R3t: the reader's poison_dirs is present" "$(printf '%s' "$R_FN" | head -n 1)" "poison_dirs() {"
check "R3t: the two bodies are byte-identical" "$([ -n "$W_FN" ] && [ "$W_FN" = "$R_FN" ] && echo same)" "same"
pd_out() { (unset HIMMEL_SUBAGENT_STATE_DIR; eval "$1"; if [ "$2" = set ]; then XDG_RUNTIME_DIR="$W/xdg"; else unset XDG_RUNTIME_DIR; fi; poison_dirs) 2>/dev/null; }
check "R3p: writer, XDG set vs unset" "$(pd_out "$W_FN" set)" "$(pd_out "$W_FN" unset)"
check "R3p: reader, XDG set vs unset" "$(pd_out "$R_FN" set)" "$(pd_out "$R_FN" unset)"
check "R3p: writer and reader agree" "$(pd_out "$W_FN" set)" "$(pd_out "$R_FN" unset)"
contains "R3p: the /tmp poison dir is uid-named" "$(pd_out "$R_FN" unset)" "/tmp/himmel-subagent-poison-$(id -u)"
check "R3p: with the seam set, the only poison dir is <state>.poison" "$( (eval "$R_FN"; poison_dirs) 2>/dev/null)" "$POISON"
if [ "$(id -u)" -ne 0 ]; then
    start_X
    chmod 500 "$STATE"; chmod 400 "$REC"
    feed "$(p_sstart agent-P)" XDG_RUNTIME_DIR="$W/xdg" 2>/dev/null
    chmod 700 "$STATE"; chmod 600 "$REC"
    rc=0; out=$(env -u XDG_RUNTIME_DIR CLAUDE_CONFIG_DIR="$W/cfg" bash "$LS" --session "$SID" 2>&1) || rc=$?
    check "R3p: writer with XDG set fails, reader with it unset -> rc 2" "$rc" "2"
fi
start_X
mkdir -p "$W/elsewhere"; rm -rf "$POISON"; ln -s "$W/elsewhere" "$POISON"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3p: a pre-made symlink poison dir -> rc 2" "$rc" "2"
rm -f "$POISON"
start_X
printf '1004.00 0.00\n' > "$UPTIME"
n=$(lines); feed "$(p_sstart agent-Q)"
check "R3q: open past the spawn deadline -> nothing appended" "$(lines)" "$n"
check "R3q: open past the deadline -> marker" "$([ -f "$POISON/$SID" ] && echo yes)" "yes"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3q: open past the deadline -> rc 2" "$rc" "2"
start_X
printf '1004.00 0.00\n' > "$UPTIME"
n=$(lines); feed "$(p_sstop agent-X)"
check "R3q: close past the deadline -> nothing appended" "$(lines)" "$n"
check "R3q: close past the deadline -> no marker" "$([ -e "$POISON/$SID" ] && echo yes || echo no)" "no"
rc=0; out=$(read_rec 2>&1) || rc=$?
check "R3q: close past the deadline -> X still live" "$rc" "1"
reset_session
start_X
printf '# changed\n' >> "$FIXHOOK"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3r: the cwd's recorder changed -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
cp "$FIXHOOK" "$W/hook.orig"; printf '# changed\n' >> "$FIXHOOK"
feed "$(p_session compact)"
cp "$W/hook.orig" "$FIXHOOK"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3r: a later session line with another rh -> the fallback answers" "$out" "live-subagents-source=fallback"
NOHASH="$W/nohash-bin"; mkdir -p "$NOHASH"
for t in bash sh env cat jq awk sed grep id mkdir getconf wc sort tail head uname tr cut chmod rm ls dirname basename date sleep printf; do
    tp="$(command -v "$t" 2>/dev/null)" && [ -n "$tp" ] && [ "${tp#/}" != "$tp" ] && ln -sf "$tp" "$NOHASH/$t"
done
reset_record; reset_procs
feed "$(p_session startup)" PATH="$NOHASH"
feed "$(p_sstart agent-X)" PATH="$NOHASH"
check "R3r: no hash tool -> empty rh" "$(head -n 1 "$REC" 2>/dev/null | jq -r 'select(.ev == "session" and .rh == "") | "ok"' 2>/dev/null)" "ok"
rc=0; out=$(read_rec 2>&1) || rc=$?
contains "R3r: an empty rh -> the fallback answers" "$out" "live-subagents-source=fallback"
start_X
as_proc none
feed "$(p_sstart agent-S)"
check "R3s: an unresolved walk still appends, with proc empty" "$(last_line | jq -r 'select(.ev == "open" and .key == "agent:S" and .proc == "") | "ok"' 2>/dev/null)" "ok"
check "R3s: and makes no marker" "$([ -e "$POISON/$SID" ] && echo yes || echo no)" "no"
until [ "$(date +%N | cut -c1)" -ge 9 ]; do sleep 0.02; done
n=$(lines); feed "$(p_sstart agent-S1)" RECORD_TEST_PS_SLEEP=0.15
check "R3s: an unresolved walk that crosses a wall-second boundary still appends" "$(lines)" "$((n + 1))"
check "R3s: and makes no marker" "$([ -e "$POISON/$SID" ] && echo yes || echo no)" "no"
n=$(lines); feed "$(p_sstart agent-S2)" RECORD_TEST_PS_SLEEP=2
check "R3s: an unresolved walk past the 1 s own-start limit -> nothing appended" "$(lines)" "$n"
check "R3s: and an open marks the session" "$([ -f "$POISON/$SID" ] && echo yes)" "yes"
start_X
as_proc bg
feed "$(p_sstart agent-BG)"
check "R3f-walk: a background session's claude.exe process is the proc" \
    "$(last_line | jq -r 'select(.ev == "open" and .key == "agent:BG") | .proc' 2>/dev/null)" "6000@70000"
as_proc under
feed "$(p_sstart agent-UN)"
check "R3f-walk: a claude session under a claude.exe supervisor is the proc (nearest wins)" \
    "$(last_line | jq -r 'select(.ev == "open" and .key == "agent:UN") | .proc' 2>/dev/null)" "7000@80000"
reset_record

if [ "$fails" -ne 0 ]; then
    echo "FAILED: $fails"
    exit 1
fi
echo "PASS"
