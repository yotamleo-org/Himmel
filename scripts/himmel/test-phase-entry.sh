#!/usr/bin/env bash
# scripts/himmel/test-phase-entry.sh - a fault of the runtime runs today's command once with the same call; only a clean allow or refusal does not.
# Promise: a missing, crashing, hanging or garbled runtime would refuse a call, or let it pass without today's checks.
# Platform guard: Linux/macOS bash 3.2+ and jq. Uses a fake runtime under a temporary HOME.
set -uo pipefail
unset HIMMEL_HOOK_INTEGRITY_DIR

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
export HOME="$tmp/home" CLAUDE_PROJECT_DIR="$tmp/proj"; mkdir -p "$HOME" "$CLAUDE_PROJECT_DIR/scripts/himmel/phase"
printf 'a.sh\nb.sh\n' > "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/group-a.checks"
export CALLS="$tmp/calls" SEEN="$tmp/seen" ARGS="$tmp/args"
export MARK=$$
fails=0; passes=0
pass()  { echo "ok - $1"; passes=$((passes+1)); }
flunk() { echo "FAIL - $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }

WRAP="$HERE/phase-entry.sh"
BIN="$HOME/.himmel/phase/himmel"
LOG="$HOME/.himmel/log/fallback.log"
PAYLOAD='{"session_id":"s-1","tool_name":"Bash"}'
# shellcheck disable=SC2016  # expanded by the shell that runs today's command
TODAY='echo run >> "$CALLS"; cat > "$SEEN"; echo today-out; echo today-err >&2; exit 2'

install_fake() {
    mkdir -p "$HOME/.himmel/phase"
    cat > "$BIN" <<'FAKE'
#!/bin/sh
echo "$*" > "$ARGS"
cat > /dev/null
while [ $# -gt 1 ]; do [ "$1" != --report ] || report=$2; shift; done
ran() { printf '%s\n' "$@" > "$report"; }
all() { ran 'ran a.sh' 'ran b.sh' "$1"; }
case "${FAKE:-allow}" in
    allow) all allow; exit 0 ;;
    allow_json) all allow; echo '{"hookSpecificOutput":{"additionalContext":"hi"}}'; echo note >&2; exit 0 ;;
    refuse) ran 'ran a.sh' 'deny a.sh'; echo '{"decision":"block","reason":"nope"}'; echo 'refused: nope' >&2; exit 42 ;;
    refuse_quiet) all 'deny b.sh'; echo '{"hookSpecificOutput":{"permissionDecisionReason":"quiet nope"}}'; exit 42 ;;
    status) all allow; echo '{}'; exit 1 ;;
    usage) exit 2 ;;
    killed) all allow; kill -9 $$ ;;
    hang) exec sleep 30 ;;
    half) all allow; printf '{"decision":"al'; exit 0 ;;
    two) all allow; echo '{}'; echo '{}'; exit 0 ;;
    bare42) all 'deny b.sh'; exit 42 ;;
    no_report) echo 'himmel: the checks were not run' >&2; exit 0 ;;
    empty_report) : > "$report"; exit 0 ;;
    one_check_short) ran 'ran a.sh' allow; exit 0 ;;
    allow_says_deny) all 'deny b.sh'; exit 0 ;;
    refusal_unreported) echo '{"decision":"block"}'; exit 42 ;;
    refusal_wrong_name) ran 'ran a.sh' 'deny b.sh'; echo '{"decision":"block"}'; exit 42 ;;
    child) sleep 287.$MARK & kid=$!; trap 'kill "$kid"; exit 44' TERM; wait "$kid" ;;
    stubborn) trap '' TERM; exec sleep 287.$MARK ;;
    worker) sh -c 'trap "" TERM; exec sleep 287.$MARK' & wait ;;
    crash_before) ran 'fault a.sh' 'ran b.sh' 'deny b.sh'; echo '{"decision":"block"}'; echo 'refused: b' >&2; exit 42 ;;
    fault_in_allow) ran 'fault a.sh' 'ran b.sh' allow; exit 0 ;;
    fault_refuser) ran 'ran a.sh' 'fault b.sh' 'deny b.sh'; echo '{"decision":"block"}'; exit 42 ;;
esac
FAKE
    chmod 755 "$BIN"
    record_placing
    pin_program
}
RECORDS="$HOME/.claude/himmel/hook-integrity"
PIN="$CLAUDE_PROJECT_DIR/scripts/hooks/lib/phase-pin.sh"
NOTE="$RECORDS/s-1.phase-pin"
sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'; else shasum -a 256 "$1" | awk '{ print $1 }'; fi; }
record_session() { printf '{"pins":{"scripts/hooks/lib/phase-pin.sh":"%s"}}' "$(git hash-object --no-filters "$PIN")" > "$RECORDS/s-1.json"; }
pin_program() {
    mkdir -p "${PIN%/*}" "$RECORDS"
    write_pin "$(entry_line group-a)"
}
ZEROS=0000000000000000000000000000000000000000000000000000000000000000
entry_line() { printf "PHASE_PIN_ENTRY='%s %s %s'" "$1" "$ZEROS" "$ZEROS"; }
write_pin() {
    printf '%s\n' "PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "PHASE_PIN_WRAPPER=$ZEROS" "$@" > "$PIN"
    record_session
    rm -f "$NOTE"
}
record_placing() {
    printf 'size=%s\nmtime=%s\n' "$(wc -c < "$BIN" | tr -d ' ')" "$(stat -c %Y "$BIN" 2>/dev/null || stat -f %m "$BIN")" > "$HOME/.himmel/phase/placed"
}
answered() { if [ -f "$HOME/.himmel/log/answered.log" ]; then grep -cx 'entry=group-a' "$HOME/.himmel/log/answered.log"; else echo 0; fi; }

run() {
    local mode=$1 event=$2 limit=${3:-30}
    rm -f "$CALLS" "$SEEN" "$ARGS" "$LOG"
    out=$(printf '%s' "$PAYLOAD" | FAKE=$mode bash -p "$WRAP" "$event" group-a "$limit" "$TODAY" 2>"$tmp/err"); rc=$?
    err=$(cat "$tmp/err")
}
times_run() { if [ -f "$CALLS" ]; then wc -l < "$CALLS" | tr -d ' '; else echo 0; fi; }
today_ran() {
    check "$1: today's command ran once" "$(times_run)" "1"
    check "$1: with the same call" "$(cat "$SEEN" 2>/dev/null)" "$PAYLOAD"
    check "$1: its exit code is unchanged" "$rc" "2"
    check "$1: its stdout is unchanged" "$out" "today-out"
    check "$1: its stderr is unchanged" "$err" "today-err"
}
today_not_run() { check "$1: today's command did not run" "$(times_run)" "0"; }

run allow PostToolUse
today_ran "no program file"
check "no program file: no log line" "$([ -e "$LOG" ] && echo yes || echo no)" "no"

install_fake

run allow PostToolUse
today_not_run "clean allow, no output"
check "clean allow, no output: exit 0" "$rc" "0"
check "clean allow, no output: nothing printed" "$out$err" ""
check "the program gets this entry's checks only, and a report file" "$(sed 's/ --report .*/ --report/' "$ARGS")" "hook --harness claude --event PostToolUse --index $CLAUDE_PROJECT_DIR/scripts/himmel/phase/group-a.json --report"

run allow_json PostToolUse
today_not_run "clean allow with an answer"
check "clean allow with an answer: exit 0" "$rc" "0"
check "clean allow with an answer: stdout passes" "$out" '{"hookSpecificOutput":{"additionalContext":"hi"}}'
check "clean allow with an answer: stderr passes" "$err" "note"

for ev in PreToolUse PostToolUse Stop PreCompact; do
    run refuse "$ev"
    today_not_run "$ev clean refusal"
    check "$ev clean refusal: exit 2" "$rc" "2"
    check "$ev clean refusal: the reason is on stderr" "$err" "refused: nope"
done
run refuse_quiet PreToolUse
check "refusal with the reason only in the answer: exit 2" "$rc" "2"
check "refusal with the reason only in the answer: it reaches stderr" "$err" "quiet nope"

for mode in status usage killed hang half two bare42 no_report empty_report one_check_short allow_says_deny refusal_unreported refusal_wrong_name fault_in_allow fault_refuser; do
    run "$mode" PreToolUse 6
    today_ran "fault $mode"
    check "fault $mode: one log line" "$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')" "1"
    check "fault $mode: the line names entry, event and session" "$(grep -c ' entry=group-a event=PreToolUse .* session=s-1$' "$LOG" 2>/dev/null)" "1"
done
run crash_before PreToolUse
today_not_run "a check that crashed before the refusing one"
check "a check that crashed before the refusing one: the refusal counts" "$rc" "2"
run hang PostToolUse 3
check "time over: the log says so" "$(grep -c ' cause=time ' "$LOG" 2>/dev/null)" "1"
run status PostToolUse
check "status fault: the log has cause and status" "$(grep -c ' cause=status status=1 ' "$LOG" 2>/dev/null)" "1"

mv "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/group-a.checks" "$tmp/checks"
run allow PostToolUse
today_ran "no list of the entry's checks"
mv "$tmp/checks" "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/group-a.checks"

rm -f "$HOME/.himmel/log/answered.log"
run allow PostToolUse
run refuse PostToolUse
check "a call the program answered is counted" "$(answered)" "2"
run status PostToolUse
check "a fallback is not counted as answered" "$(answered)" "2"

rm -f "$HOME/.himmel/phase/placed"
run allow PostToolUse
today_ran "program with no record of its placing"
record_placing
printf '# changed\n' >> "$BIN"
run allow PostToolUse
today_ran "program changed after its placing"
check "changed program: the log says so" "$(grep -c ' cause=changed ' "$LOG" 2>/dev/null)" "1"
check "changed program: it is not started" "$([ -e "$ARGS" ] && echo yes || echo no)" "no"
install_fake

pinned_out() {
    today_ran "$1"
    check "$1: the program is not started" "$([ -e "$ARGS" ] && echo yes || echo no)" "no"
    check "$1: the log says so" "$(grep -c " cause=${2:-pin} " "$LOG" 2>/dev/null)" "1"
}
install_fake
rm -f "$RECORDS/s-1.json"
run allow PreToolUse
pinned_out "before a call, no session record"
run allow PostToolUse
today_not_run "after a call the pin is not asked"
for ev in Stop SubagentStop PreCompact; do
    run allow "$ev"
    today_not_run "$ev is wrapped by no phase yet: add it to pinned_events on the day it is"
done
printf '{"pins":{}}' > "$RECORDS/s-1.json"
run allow PreToolUse
pinned_out "no entry for the pin file in the session record"
record_session
printf 'PHASE_PIN_INDEX=0\n' >> "$PIN"
run allow PreToolUse
pinned_out "pin file changed after the session record"
pin_program
printf '# other\n' >> "$BIN"
run allow PreToolUse
pinned_out "program that is not the pinned one" pin-changed
install_fake
form_fault() {
    local what=$1
    shift
    install_fake
    write_pin "$@"
    run allow PreToolUse
    pinned_out "$what"
}
form_fault "no line for this entry" "$(entry_line group-b)"
form_fault "a comment line" "$(entry_line group-a)" '# note'
form_fault "a blank line" "$(entry_line group-a)" ''
form_fault "the old lines without a name" "PHASE_PIN_INDEX=$ZEROS" "PHASE_PIN_CHECKS=$ZEROS"
form_fault "a name twice" "$(entry_line group-a)" "$(entry_line group-a)"
form_fault "names out of order" "$(entry_line group-b)" "$(entry_line group-a)"
form_fault "a name with a capital" "$(entry_line Group)" "$(entry_line group-a)"
form_fault "a short digest" "PHASE_PIN_ENTRY='group-a 0 $ZEROS'"
install_fake
printf '%s\n' "PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "$(entry_line group-a)" > "$PIN"
record_session
run allow PreToolUse
pinned_out "no wrapper line"
install_fake
write_pin "$(entry_line group-0)" "$(entry_line group-a)" "$(entry_line group-b)"
run allow PreToolUse
today_not_run "a pin file with more entries"
install_fake
run allow PreToolUse
ran=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse group-b 30 'echo today' 2>/dev/null)
check "another entry of the session without its line: today's command" "$ran" "today"
install_fake
mkdir -p "$tmp/swap"
# shellcheck disable=SC2016  # expanded by the stand-in when it runs
printf '#!/bin/sh\nsleep 0.1\nchmod 700 "%s"\nexec %s "$@"\n' "$BIN" "$(command -v sha256sum)" > "$tmp/swap/sha256sum"
chmod 755 "$tmp/swap/sha256sum"
PATH="$tmp/swap:$PATH" run allow PreToolUse
pinned_out "program touched while its digest is taken" pin-changed
check "program touched while its digest is taken: no note of it" "$([ -e "$NOTE" ] && echo yes || echo no)" "no"
install_fake
mkdir -p "$tmp/elsewhere"
mv "$RECORDS/s-1.json" "$tmp/elsewhere/"
HIMMEL_HOOK_INTEGRITY_DIR="$tmp/elsewhere" run allow PreToolUse
today_not_run "session record in the recorder's own folder"

install_fake
run allow PreToolUse
today_not_run "first call of the pinned program"
run allow PreToolUse
today_not_run "a later call of the same program"
sleep 0.1
chmod 700 "$BIN"
run allow PreToolUse
pinned_out "program touched after the session's first call" pin-changed
ran=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse group-a 30 'echo today' 2>/dev/null)
sleep 0.5
check "a changed program: today's command runs on every such call" "$ran" "today"
check "a changed program: one log line per session" "$(grep -c ' cause=pin-changed ' "$LOG" 2>/dev/null)" "1"

install_fake
rm -f "$RECORDS/s-1.json" "$LOG"
for _ in 1 2; do printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse group-a 9 'true' > /dev/null 2>&1; done
check "behind the pin: one log line per session" "$(grep -c ' cause=pin ' "$LOG" 2>/dev/null)" "1"
install_fake

left_over() { pgrep -f "^sleep 2[789]7[.]$MARK\$" | wc -l | tr -d ' '; }
late=10; [ -n "${EPOCHREALTIME:-}" ] || late=11
for mode in child stubborn worker; do
    install_fake
    started=$SECONDS
    run "$mode" PreToolUse 180
    today_ran "program past its time, $mode"
    check "program past its time, $mode: today's command starts inside the deadline" "$([ $((SECONDS - started)) -le $late ] && echo yes || echo no)" "yes"
    check "program past its time, $mode: no process is left" "$(left_over)" "0"
    pkill -f "^sleep 287[.]$MARK\$"
done
mkdir -p "$tmp/after-jq"
printf '#!/bin/sh\nsleep 297.%s\n' "$MARK" > "$tmp/after-jq/jq"; chmod 755 "$tmp/after-jq/jq"
install_fake
started=$SECONDS
out=$(printf '%s' "$PAYLOAD" | FAKE=allow_json PATH="$tmp/after-jq:$PATH" bash -p "$WRAP" PostToolUse group-a 180 'echo today' 2>/dev/null)
check "a hanging jq after the program: today's command starts by second ten" "$([ $((SECONDS - started)) -le 10 ] && echo yes || echo no) $out" "yes today"
check "a hanging jq after the program: no process is left" "$(left_over)" "0"
for tool in git jq sha256sum; do
    mkdir -p "$tmp/hang-$tool"
    printf '#!/bin/sh\nsleep 297.%s\n' "$MARK" > "$tmp/hang-$tool/$tool"
    chmod 755 "$tmp/hang-$tool/$tool"
    install_fake
    started=$SECONDS
    PATH="$tmp/hang-$tool:$PATH" run allow PreToolUse 180
    took=$((SECONDS - started))
    today_ran "a hanging $tool before the program"
    check "a hanging $tool: today's command starts by second ten" "$([ "$took" -le 10 ] && echo yes || echo "no, $took")" "yes"
    check "a hanging $tool: the log says the pin check ran out of time" "$(grep -c ' cause=pin-time ' "$LOG" 2>/dev/null)" "1"
    check "a hanging $tool: no process is left" "$(left_over)" "0"
done
mkdir -p "$tmp/hang-wc"; printf '#!/bin/sh\nsleep 277.%s\n' "$MARK" > "$tmp/hang-wc/wc"; chmod 755 "$tmp/hang-wc/wc"
install_fake
started=$SECONDS
out=$(printf '%s' "$PAYLOAD" | PATH="$tmp/hang-wc:$PATH" bash -p "$WRAP" PostToolUse group-a 180 'echo today' 2>/dev/null)
check "a hanging step after a call: today's command starts by second ten" "$([ $((SECONDS - started)) -le 10 ] && echo yes || echo no) $out" "yes today"
check "a hanging step after a call: no process is left" "$(left_over)" "0"

started=$SECONDS
run hang PostToolUse 180
check "a long entry limit: the program is ended at ten seconds" "$([ $((SECONDS - started)) -le 10 ] && echo yes || echo no) $(grep -c ' cause=time ' "$LOG" 2>/dev/null)" "yes 1"

started=$SECONDS
printf '%s' "$PAYLOAD" | FAKE=hang bash -p "$WRAP" PostToolUse record-subagent-state 60 'true' > /dev/null 2>&1
check "record-subagent-state: the program gets one second" "$([ $((SECONDS - started)) -lt 15 ] && echo yes || echo no)" "yes"

clocked() {
    rm -f "$CALLS" "$ARGS" "$LOG"
    from=${EPOCHREALTIME/[.,]/}
    out=$(printf '%s' "$PAYLOAD" | FAKE=hang bash -p -c "$1"' . "$0" "$@"' "$WRAP" PostToolUse group-a 180 "$TODAY" 2>/dev/null)
    took=$(((${EPOCHREALTIME/[.,]/} - from) / 1000))
}
install_fake
if [ -n "${EPOCHREALTIME:-}" ]; then
    # shellcheck disable=SC2016
    clocked 'unset EPOCHREALTIME; EPOCHREALTIME=2000000000.000000; set -T; trap '\''[ "$BASH_COMMAND" != time_left ] || EPOCHREALTIME=1000000000.000000'\'' DEBUG;'
    check "the clock steps back during a call: the wait never exceeds its share" "$([ "$took" -le 10000 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
    mkdir -p "$tmp/slow-wc"; printf '#!/bin/sh\nsleep 3\nexec "%s" "$@"\n' "$(command -v wc)" > "$tmp/slow-wc/wc"; chmod 755 "$tmp/slow-wc/wc"
    # shellcheck disable=SC2016
    PATH="$tmp/slow-wc:$PATH" clocked 'unset EPOCHREALTIME; EPOCHREALTIME=2000000000.000000; set -T; trap '\''[ "$BASH_COMMAND" != time_left ] || { jumps=$((${jumps:-0} + 1)); [ "$jumps" -lt 2 ] || EPOCHREALTIME=1000000000.000000; }'\'' DEBUG;'
    check "the clock steps back after a slow first wait: the two waits stay within one share" "$([ "$took" -le 10000 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
    clocked 'unset EPOCHREALTIME;'
    check "a clock of whole seconds: a second is left unused" "$([ "$took" -le 9500 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
else
    echo "SKIP the clock rows: this bash has no EPOCHREALTIME to time them"
fi

chmod 644 "$BIN"
run allow PostToolUse
today_ran "program that cannot be run"
chmod 755 "$BIN"

run hang PostToolUse 2
today_ran "limit too short for the program"
check "limit too short for the program: the program is not started" "$([ -e "$ARGS" ] && echo yes || echo no)" "no"

if [ "$(id -u)" != 0 ]; then
    chmod 500 "$HOME/.himmel/phase"
    run allow PostToolUse
    today_ran "wrapper that cannot keep the call"
    chmod 700 "$HOME/.himmel/phase"
fi

out=$(trap '' XFSZ; ulimit -f 0; printf '%s' "$PAYLOAD" | bash -p "$WRAP" PostToolUse group-a 9 'cat; exit 7' 2>/dev/null); rc=$?
check "no file can be written: today's command gets the same call" "$out" "$PAYLOAD"
check "no file can be written: its exit code is unchanged" "$rc" "7"

ends() { out=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" "$1" group-a 30 "$2" 2>"$tmp/err"); rc=$?; }
TODAY_LOG="$HOME/.himmel/log/today.log"
for program in present absent; do
    install_fake
    rm -f "$RECORDS/s-1.json" "$TODAY_LOG"
    [ "$program" = present ] || rm -f "$BIN"
    ends PreToolUse 'echo allow-answer; exit 1'
    check "program $program, today's chain ends with 1 before a command: the command is not stopped" "$rc" "0"
    check "program $program: nothing it printed is an answer" "$out" ""
    check "program $program: what it printed is on stderr" "$(grep -c '^allow-answer$' "$tmp/err")" "1"
    check "program $program: one line names the code" "$(grep -c 'ended with code 1' "$tmp/err")" "1"
    check "program $program: the code is recorded" "$(grep -c ' entry=group-a event=PreToolUse status=1$' "$TODAY_LOG" 2>/dev/null)" "1"
    ends PreToolUse 'kill -9 $$'
    check "program $program, today's command ended by a signal: refused, and the line names it" "$rc $(grep -c 'signal 9 (KILL)' "$tmp/err")" "2 1"
    ends PreToolUse 'echo allow-answer; no-such-program-13011'
    check "program $program, today's command ends with 127: not refused, line and record, no answer" "$rc [$out] $(grep -c 'ended with code 127' "$tmp/err") $(grep -c ' status=127$' "$TODAY_LOG" 2>/dev/null)" "0 [] 1 1"
    ends PreToolUse 'cat; exit 2'
    check "program $program, today's chain ends with 2: its stdout and its call pass" "$out $rc" "$PAYLOAD 2"
    ends PreToolUse 'exit 0'
    check "program $program, today's chain ends with 0: unchanged" "$rc" "0"
    FAKE=status ends PostToolUse 'echo after; exit 1'
    check "program $program, after a call the code and stdout are unchanged" "$out $rc" "after 1"
done
install_fake

stopped() {
    printf '%s' "$PAYLOAD" | FAKE=hang bash -p "$WRAP" "$1" group-a 30 'true' > /dev/null 2>&1 &
    local wrapper=$!
    sleep 2
    kill -TERM "$wrapper"
    wait "$wrapper"
    rc=$?
}
stopped PreToolUse
check "wrapper told to stop on a blocking event: exit 2" "$rc" "2"
stopped PostToolUse
check "wrapper told to stop elsewhere: exit 0" "$rc" "0"

out=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse group-a 9 2>/dev/null); check "no command given, blocking event: exit 2" "$?" "2"
out=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PostToolUse group-a 9 2>/dev/null); check "no command given elsewhere: exit 0" "$?" "0"

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
