#!/usr/bin/env bash
# scripts/hooks/test-record-subagent-state.sh - suite: record-subagent-state.sh,
# the one writer of the subagent record that live-subagents.sh reads.
#
# Hermetic: the record, its poison dir, the hook-integrity pins and the fixture
# project live in a mktemp dir; the hook's `ps`, /proc and uptime are stubbed.
# The R-numbers are the design plan's RED rows. The fold rules themselves
# (sweeps, dead processes, poison, completeness) are covered by
# scripts/handover/chief-kit/test-live-subagents.sh, which drives this hook too.
#
# R5 replays fixtures/record-subagent-state/: replay.jsonl holds one hook payload
# per line in the order Claude Code fired them, expected.jsonl the record lines
# they must produce (ts, proc, cwd and rh removed), and source.txt says where the
# payloads came from. R6 runs each of the seven wired commands from the worktree's
# .claude/settings.json, R7 checks the foreign entries' shape, R8 the one writer.
#
# Platform guard: Linux bash 3.2+ (jq, node for the wired-command rows).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
HOOK="$HERE/record-subagent-state.sh"
LS="$REPO/scripts/handover/chief-kit/live-subagents.sh"
FIXDIR="$HERE/fixtures/record-subagent-state"

W="$(mktemp -d "${TMPDIR:-/tmp}/rss-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }

export HIMMEL_SUBAGENT_STATE_DIR="$W/state" CLAUDE_CONFIG_DIR="$W/cfg" HANDOVER_DIR="$W/handover-root" XDG_RUNTIME_DIR="$W/xdg"
export HIMMEL_HOOK_INTEGRITY_DIR="$W/integrity"
mkdir -p "$XDG_RUNTIME_DIR" "$HIMMEL_HOOK_INTEGRITY_DIR" "$CLAUDE_CONFIG_DIR"
STATE="$HIMMEL_SUBAGENT_STATE_DIR"

FIXPROJ="$W/fixproj"
mkdir -p "$FIXPROJ/.claude" "$FIXPROJ/scripts/hooks"
cp "$HOOK" "$FIXPROJ/scripts/hooks/record-subagent-state.sh" 2>/dev/null
jq -n --arg c 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/record-subagent-state.sh"; exit 0' '
    def e($m): [({hooks:[{type:"command",command:$c,timeout:10}]} + (if $m then {matcher:$m} else {} end))];
    {hooks:{SessionStart:e(null),PreToolUse:e("Agent"),PostToolUse:e("Agent"),PostToolUseFailure:e("Agent"),
            SubagentStart:e(null),SubagentStop:e(null),Stop:e(null)}}' > "$FIXPROJ/.claude/settings.json"

FAKEPROC="$W/fakeproc"; UPTIME="$W/uptime"; PS_TABLE="$W/ps-table"; PS_STUB="$W/bin/ps-stub"
mkdir -p "$W/bin" "$FAKEPROC/4000" "$FAKEPROC/4001"
cat > "$PS_STUB" <<'STUB'
#!/usr/bin/env bash
fmt="" pid=""
while [ "$#" -gt 0 ]; do
    case "$1" in -o) fmt="$2"; shift 2 ;; -p) pid="$2"; shift 2 ;; *) shift ;; esac
done
[ -n "${RECORD_TEST_PS_SLEEP:-}" ] && sleep "$RECORD_TEST_PS_SLEEP"
line=$(awk -v p="$pid" '$1 == p' "$RECORD_TEST_PS_TABLE")
[ -n "$line" ] || line=$(awk '$1 == "*"' "$RECORD_TEST_PS_TABLE")
[ -n "$line" ] || exit 1
set -f; set -- $line
case "$fmt" in ppid=,comm=) echo "  $2 $3" ;; *) exit 1 ;; esac
STUB
chmod +x "$PS_STUB"
printf '* 4001 node\n4001 4000 sh\n4000 1 claude\n1 0 systemd\n' > "$PS_TABLE"
printf '4000 (claude) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 50000 0 0\n' > "$FAKEPROC/4000/stat"
printf '4001 (sh) S 4000 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 100000 0 0\n' > "$FAKEPROC/4001/stat"
printf '1000.50 0.00\n' > "$UPTIME"
feed() {
    env CLAUDE_PROJECT_DIR="$FIXPROJ" RECORD_SUBAGENT_PS="$PS_STUB" RECORD_SUBAGENT_PROC_ROOT="$FAKEPROC" \
        RECORD_SUBAGENT_UPTIME="$UPTIME" RECORD_TEST_PS_TABLE="$PS_TABLE" bash "$FIXPROJ/scripts/hooks/record-subagent-state.sh"
}

check "R5: the replay fixture exists" "$([ -f "$FIXDIR/replay.jsonl" ] && [ -f "$FIXDIR/expected.jsonl" ] && echo yes)" "yes"
echo "# R5 payloads: $(head -n 1 "$FIXDIR/source.txt" 2>/dev/null)"
R5_SID="$(head -n 1 "$FIXDIR/replay.jsonl" 2>/dev/null | jq -r '.session_id' 2>/dev/null)"
case "$R5_SID" in 11111111-2222-3333-4444-555555555555) R5_SID="" ;; esac
REC="$STATE/$R5_SID.jsonl"
stdout_all="" seen_start=0 after_start_rc="" after_start_out=""
while IFS= read -r payload; do
    [ -n "$payload" ] || continue
    stdout_all="$stdout_all$(printf '%s' "$payload" | feed 2>/dev/null)"
    if [ "$seen_start" -eq 0 ] && [ "$(printf '%s' "$payload" | jq -r '.hook_event_name' 2>/dev/null)" = SubagentStart ]; then
        seen_start=1
        after_start_rc=0; after_start_out=$(bash "$LS" --session "$R5_SID" 2>&1) || after_start_rc=$?
    fi
done < "$FIXDIR/replay.jsonl"
check "R5: the hook printed nothing on stdout" "$stdout_all" ""
check "R5: the record lines (ts, proc, cwd, rh aside)" \
    "$(jq -c 'del(.ts, .proc, .cwd, .rh)' "$REC" 2>/dev/null)" "$(jq -c '.' "$FIXDIR/expected.jsonl" 2>/dev/null)"
check "R5: the session line carries the project dir" "$(head -n 1 "$REC" 2>/dev/null | jq -r '.cwd' 2>/dev/null)" "$FIXPROJ"
check "R5: every line carries P's proc" "$(jq -r '.proc' "$REC" 2>/dev/null | sort -u)" "4000@50000"
check "R5: after the child's SubagentStart the check reads it live" "$after_start_rc" "1"
contains "R5: from the record" "$after_start_out" "live-subagents-source=record"
rc=0; out=$(bash "$LS" --session "$R5_SID" 2>&1) || rc=$?
check "R5: after its stop the check reads none" "$rc" "0"
contains "R5: count 0" "$out" "live-subagents=0"

EVENTS="SessionStart PreToolUse PostToolUse PostToolUseFailure SubagentStart SubagentStop Stop"
SID6="5eed5eed-0000-4000-8000-000000000006"
payload_for() {
    jq -nc --arg e "$1" --arg s "$SID6" '{hook_event_name:$e,session_id:$s,source:"startup",tool_name:"Agent",tool_use_id:"toolu_R6",
        tool_input:{subagent_type:"judge-ro",description:"d"},tool_response:{status:"completed"},agent_id:"agent-R6",agent_type:"judge-ro",background_tasks:[]}'
}
toolbin() {
    local d="$1" t tp; shift; mkdir -p "$d"
    for t in bash sh env cat jq awk sed grep id mkdir getconf wc sort tail head uname tr cut chmod rm ls dirname basename date sleep stat sha256sum shasum node; do
        case " $* " in *" $t "*) continue ;; esac
        tp="$(command -v "$t" 2>/dev/null)" && [ "${tp#/}" != "$tp" ] && ln -sf "$tp" "$d/$t"
    done
}
toolbin "$W/nojq" jq
toolbin "$W/nobash" bash
mkdir -p "$W/ro"; RO_STATE="$W/ro/state"
SH="$(command -v sh)"
for ev in $EVENTS; do
    cmd="$(jq -r --arg e "$ev" '[.hooks[$e][]?.hooks[]?.command | select(type == "string" and contains("record-subagent-state.sh"))] | .[0] // empty' "$REPO/.claude/settings.json")"
    check "R6: $ev wires the recorder" "$([ -n "$cmd" ] && echo yes)" "yes"
    [ -n "$cmd" ] || continue
    good="$(payload_for "$ev")"
    run_case() {
        local label="$1" p="$2" rc=0 out; shift 2
        printf '%s' "$p" | env CLAUDE_PROJECT_DIR="$REPO" RECORD_SUBAGENT_PS="$PS_STUB" RECORD_TEST_PS_TABLE="$PS_TABLE" \
            RECORD_SUBAGENT_PROC_ROOT="$FAKEPROC" RECORD_SUBAGENT_UPTIME="$UPTIME" "$@" "$SH" -c "$cmd" >/dev/null 2>&1 || rc=$?
        check "R6: $ev wired, $label -> exit 0" "$rc" "0"
        rc=0
        out=$(printf '%s' "$p" | env CLAUDE_PROJECT_DIR="$REPO" RECORD_SUBAGENT_PS="$PS_STUB" RECORD_TEST_PS_TABLE="$PS_TABLE" \
            RECORD_SUBAGENT_PROC_ROOT="$FAKEPROC" RECORD_SUBAGENT_UPTIME="$UPTIME" "$@" bash "$HOOK" 2>/dev/null) || rc=$?
        check "R6: $ev script, $label -> exit 0" "$rc" "0"
        check "R6: $ev script, $label -> empty stdout" "$out" ""
    }
    run_case "invalid JSON" "not json {"
    if [ "$(id -u)" -ne 0 ]; then
        chmod 500 "$W/ro"
        run_case "an unwritable state dir" "$good" HIMMEL_SUBAGENT_STATE_DIR="$RO_STATE"
        chmod 700 "$W/ro"
    fi
    run_case "no jq on PATH" "$good" PATH="$W/nojq"
    case "$ev" in
        PreToolUse|SubagentStart)
            rm -rf "$STATE.poison"
            printf '%s' "$good" | env RECORD_SUBAGENT_PS="$PS_STUB" RECORD_TEST_PS_TABLE="$PS_TABLE" PATH="$W/nojq" bash "$HOOK" 2>/dev/null
            check "R6: $ev with no jq still marks the session" "$([ -f "$STATE.poison/$SID6" ] && echo yes)" "yes" ;;
        Stop)
            rm -rf "$STATE.poison"
            printf '%s' "$good" | env RECORD_SUBAGENT_PS="$PS_STUB" RECORD_TEST_PS_TABLE="$PS_TABLE" PATH="$W/nojq" bash "$HOOK" 2>/dev/null
            check "R6: Stop with no jq marks nothing" "$([ -e "$STATE.poison/$SID6" ] && echo yes || echo no)" "no" ;;
    esac
    case "$ev" in
        SubagentStart|SubagentStop|Stop)
            rc=0; printf '%s' "$good" | env CLAUDE_PROJECT_DIR="$REPO" PATH="$W/nobash" "$SH" -c "$cmd" >/dev/null 2>&1 || rc=$?
            check "R6: $ev wired, no bash on PATH -> exit 0" "$rc" "0" ;;
    esac
done
rm -rf "${STATE:?}/$SID6.jsonl" "$STATE.poison"

for ev in SubagentStart SubagentStop; do
    n="$(jq --arg e "$ev" '[.hooks[$e][]?.hooks[]?] | length' "$REPO/.claude/settings.json")"
    check "R7: exactly one $ev entry" "$n" "1"
    cmd="$(jq -r --arg e "$ev" '.hooks[$e][0].hooks[0].command // ""' "$REPO/.claude/settings.json")"
    contains "R7: the $ev entry names the recorder" "$cmd" "/scripts/hooks/record-subagent-state.sh\""
    check "R7: the $ev entry is not enqueued" "$(grep -c -F 'stop-queue.mjs' <<< "$cmd")" "0"
    check "R7: the $ev entry ends in ; exit 0" "$(case "$cmd" in (*'; exit 0') echo yes ;; esac)" "yes"
done
stop_cmd="$(jq -r '[.hooks.Stop[]?.hooks[]?.command | select(contains("record-subagent-state.sh"))] | .[0] // ""' "$REPO/.claude/settings.json")"
check "R7: the Stop entry is synchronous" "$([ -n "$stop_cmd" ] && ! grep -q -F 'stop-queue.mjs' <<< "$stop_cmd" && echo yes)" "yes"
check "R7: the Stop entry ends in ; exit 0" "$(case "$stop_cmd" in (*'; exit 0') echo yes ;; esac)" "yes"
check "R7: all seven recorder entries carry the 10 s tier" \
    "$(jq -c '[.hooks[][]?.hooks[]? | select((.command // "") | contains("record-subagent-state.sh")) | .timeout]' "$REPO/.claude/settings.json")" "[10,10,10,10,10,10,10]"
SID9="5eed5eed-0000-4000-8000-000000000009"
printf '* 1 bash\n1 0 systemd\n' > "$W/ps-none"
t0="$(date +%s%N)"
jq -nc --arg s "$SID9" '{hook_event_name:"SubagentStart",session_id:$s,agent_id:"agent-T9",agent_type:"judge-ro"}' \
    | env CLAUDE_PROJECT_DIR="$FIXPROJ" RECORD_SUBAGENT_PS="$PS_STUB" RECORD_SUBAGENT_PROC_ROOT="$FAKEPROC" RECORD_SUBAGENT_UPTIME="$UPTIME" \
        RECORD_TEST_PS_TABLE="$W/ps-none" RECORD_TEST_PS_SLEEP=0.4 bash "$FIXPROJ/scripts/hooks/record-subagent-state.sh"
ms=$(( ($(date +%s%N) - t0) / 1000000 ))
check "R7: a slow walk (0.4 s a ps call) still exits inside the recorder's own 2 s deadline, far under the 10 s entry timeout" \
    "$([ "$ms" -lt 2000 ] && echo yes || echo "no (${ms} ms)")" "yes"
check "R7: and its line is in" "$(jq -r 'select(.key == "agent:T9") | .ev' "$STATE/$SID9.jsonl" 2>/dev/null)" "open"

ALLOW="scripts/hooks/record-subagent-state.sh
scripts/handover/chief-kit/live-subagents.sh
scripts/handover/chief-kit/test-live-subagents.sh
scripts/hooks/test-record-subagent-state.sh
scripts/handover/chief-kit/test-close-wrapped-worker.sh
docs/handover/running-a-chief.md
scripts/hooks/CLAUDE.md
docs/handover/chief-sections/judge.md"
naming="$(git -C "$REPO" grep -l -e 'state/subagent-state' -e HIMMEL_SUBAGENT_STATE_DIR 2>/dev/null | sort)"
check "R8: the hook is among the files that name the record" "$(grep -c -x -F 'scripts/hooks/record-subagent-state.sh' <<< "$naming")" "1"
check "R8: only allowlisted files name the record" "$(printf '%s\n' "$naming" | grep -v -x -F -e "$ALLOW" | grep -c .)" "0"
appenders=""
while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$(basename "$f")" in test-*) continue ;; esac
    grep -q -E '>>' "$REPO/$f" 2>/dev/null && case "$f" in *.md) ;; *) appenders="$appenders $f" ;; esac
done <<EOF
$naming
EOF
check "R8: among non-test files only the hook appends" "$appenders" " scripts/hooks/record-subagent-state.sh"

if [ "$fails" -ne 0 ]; then
    echo "FAILED: $fails"
    exit 1
fi
echo "PASS"
