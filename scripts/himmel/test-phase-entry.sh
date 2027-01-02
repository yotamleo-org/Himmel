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
printf 'a.sh\nb.sh\n' > "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/shell-chain.checks"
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
    path) all allow; bash "$PROBE" > "$PROBED.new"; exit 0 ;;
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
    refusal_unreported) echo '{"decision":"block"}'; echo no >&2; exit 42 ;;
    refusal_wrong_name) ran 'ran a.sh' 'deny b.sh'; echo '{"decision":"block"}'; echo no >&2; exit 42 ;;
    refuse_text) ran 'ran a.sh' 'deny a.sh'; echo 'refused: nope' >&2; exit 42 ;;
    refuse_long) ran 'ran a.sh' 'deny a.sh'; { printf '%0300000d' 0; echo ' the way out'; } >&2; exit 42 ;;
    refuse_blank) all 'deny b.sh'; echo ' ' >&2; exit 42 ;;
    refuse_no_reason) all 'deny b.sh'; echo '{"decision":"block"}'; exit 42 ;;
    refuse_plain) all 'deny b.sh'; echo plain; echo no >&2; exit 42 ;;
    text_unreported) echo no >&2; exit 42 ;;
    text_unnamed) all deny; echo no >&2; exit 42 ;;
    child) sleep 287.$MARK & kid=$!; trap 'kill "$kid"; exit 44' TERM; wait "$kid" ;;
    stubborn) trap '' TERM; exec sleep 287.$MARK ;;
    slow_end) exec bash -c 'set -m; command -p sleep 287.$MARK & kid=$!; set +m; trap "until [ -e \"$POLLED\" ]; do sleep 0.02; done; kill -9 -- -\$kid; exit 44" TERM; wait "$kid"' ;;
    worker) sh -c 'trap "" TERM; exec sleep 287.$MARK' & wait ;;
    crash_before) ran 'fault a.sh' 'ran b.sh' 'deny b.sh'; echo '{"decision":"block"}'; echo 'refused: b' >&2; exit 42 ;;
    one_end) ran 'ran one.sh' 'end 7'; echo said; exit 7 ;;
    one_refuse) ran 'ran one.sh' 'deny one.sh'; exit 42 ;;
    one_allow) ran 'ran one.sh' allow; echo plain; exit 0 ;;
    one_silent) ran 'ran one.sh' allow; exit 0 ;;
    fault_in_allow) ran 'fault a.sh' 'ran b.sh' allow; exit 0 ;;
    fault_refuser) ran 'ran a.sh' 'fault b.sh' 'deny b.sh'; echo '{"decision":"block"}'; echo no >&2; exit 42 ;;
    gone) rm -f "${report%/*}/in"; exit 44 ;;
    why) printf '%s\n' a-check.sh 'the reason' > "$HIMMEL_ENTRY_WHY"; exit 44 ;;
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
    write_pin "$(entry_line shell-chain)"
}
ZEROS=0000000000000000000000000000000000000000000000000000000000000000
entry_line() { printf "export PHASE_PIN_ENTRY='%s %s %s'" "$1" "$ZEROS" "$ZEROS"; }
SHELL_LINE='# shellcheck shell=bash'
write_pin() {
    printf '%s\n' "$SHELL_LINE" "export PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "export PHASE_PIN_WRAPPER=$ZEROS" "$@" > "$PIN"
    record_session
    rm -f "$NOTE"
}
LIVE="$HOME/.himmel/phase/live"
live() {
    local d="$CLAUDE_PROJECT_DIR/scripts/himmel/phase"
    mkdir -p "$CLAUDE_PROJECT_DIR/scripts/hooks"
    [ -f "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh" ] || echo one > "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh"
    echo '{}' > "$d/$3.json"; echo one.sh > "$d/$3.checks"
    printf '%s %s %s %s %s\n' "$1" "$2" "$(sha_of "$BIN")" "$(sha_of "$d/$3.json")" "$(git hash-object --no-filters "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh")" > "$LIVE"
    chmod 600 "$LIVE"
}
record_placing() {
    printf 'sha256=%s\nsize=%s\nmtime=%s\n' "$(sha_of "$BIN")" "$(wc -c < "$BIN" | tr -d ' ')" "$(stat -c %Y "$BIN" 2>/dev/null || stat -f %m "$BIN")" > "$HOME/.himmel/phase/placed"
}
answered() { if [ -f "$HOME/.himmel/log/answered.log" ]; then grep -cx 'entry=shell-chain' "$HOME/.himmel/log/answered.log"; else echo 0; fi; }

run() {
    local mode=$1 event=$2 limit=${3:-30}
    rm -f "$CALLS" "$SEEN" "$ARGS" "$LOG"
    out=$(printf '%s' "$PAYLOAD" | FAKE=$mode bash -p "$WRAP" "$event" shell-chain "$limit" "$TODAY" 2>"$tmp/err"); rc=$?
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

mkdir -p "$tmp/no-sh"
ln -s "$(command -v bash)" "$tmp/no-sh/bash"
printf '%s' "$PAYLOAD" | PATH="$tmp/no-sh" "$tmp/no-sh/bash" -p "$WRAP" PreToolUse shell-chain 30 'exit 2' > /dev/null 2>&1; rc=$?
check "a PATH without sh: today's command still runs and refuses" "$rc" "2"

install_fake

run allow PostToolUse
today_not_run "clean allow, no output"
check "clean allow, no output: exit 0" "$rc" "0"
check "clean allow, no output: nothing printed" "$out$err" ""
check "the program gets this entry's checks only, and a report file" "$(sed 's/ --report .*/ --report/' "$ARGS")" "hook --harness claude --event PostToolUse --index $CLAUDE_PROJECT_DIR/scripts/himmel/phase/shell-chain.json --report"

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
    check "$ev clean refusal: the check's own answer passes" "$out" '{"decision":"block","reason":"nope"}'
    run refuse_text "$ev"
    today_not_run "$ev refusal without an answer object"
    check "$ev refusal without an answer object: the words, and nothing on stdout" "$rc [$out] $err" "2 [] refused: nope"
done
run refuse_long PostToolUse
today_not_run "a very long refusal"
check "a very long refusal: every byte arrives" "$rc [$out] $(wc -c < "$tmp/err" | tr -d ' ') $(tail -c 12 "$tmp/err")" "2 [] 300013 the way out"
run refuse_quiet PreToolUse
check "refusal with the reason only in the answer: exit 2" "$rc" "2"
check "refusal with the reason only in the answer: it reaches stderr" "$err" "quiet nope"

for mode in status usage killed hang half two bare42 no_report empty_report one_check_short allow_says_deny refusal_unreported refusal_wrong_name fault_in_allow fault_refuser refuse_blank refuse_no_reason refuse_plain text_unreported text_unnamed; do
    run "$mode" PreToolUse 15
    today_ran "fault $mode"
    check "fault $mode: the program was started" "$([ -e "$ARGS" ] && echo yes || echo no)" "yes"
    check "fault $mode: one log line" "$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')" "1"
    check "fault $mode: the line names entry, event and session" "$(grep -c ' entry=shell-chain event=PreToolUse .* session=s-1$' "$LOG" 2>/dev/null)" "1"
done
run crash_before PreToolUse
today_not_run "a check that crashed before the refusing one"
check "a check that crashed before the refusing one: the refusal counts" "$rc" "2"
run hang PostToolUse 15
check "time over: the log says so" "$(grep -c ' cause=time ' "$LOG" 2>/dev/null)" "1"
check "time over: the program was started" "$([ -e "$ARGS" ] && echo yes || echo no)" "yes"
run status PostToolUse
check "status fault: the log has cause and status" "$(grep -c ' cause=status status=1 ' "$LOG" 2>/dev/null)" "1"
run why PostToolUse
check "program fault: the log keeps the port and the reason" "$(grep -c ' cause=status status=44 session=[^ ]* port=a-check.sh why=the reason$' "$LOG" 2>/dev/null)" "1"

mv "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/shell-chain.checks" "$tmp/checks"
run allow PostToolUse
today_ran "no list of the entry's checks"
mv "$tmp/checks" "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/shell-chain.checks"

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
form_fault "a comment line" "$(entry_line shell-chain)" '# note'
form_fault "a blank line" "$(entry_line shell-chain)" ''
form_fault "the old lines without a name" "export PHASE_PIN_INDEX=$ZEROS" "export PHASE_PIN_CHECKS=$ZEROS"
form_fault "a name twice" "$(entry_line shell-chain)" "$(entry_line shell-chain)"
form_fault "names out of order" "$(entry_line shell-chain)" "$(entry_line group-b)"
form_fault "a name with two dots" "$(entry_line a.b.c)" "$(entry_line shell-chain)"
form_fault "a short digest" "export PHASE_PIN_ENTRY='shell-chain 0 $ZEROS'"
form_fault "a value not exported" "PHASE_PIN_ENTRY='shell-chain $ZEROS $ZEROS'"
install_fake
printf '%s\n' "export PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "export PHASE_PIN_WRAPPER=$ZEROS" "$(entry_line shell-chain)" > "$PIN"
record_session
run allow PreToolUse
pinned_out "no shell line"
install_fake
printf '%s\n' "$SHELL_LINE" "export PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "$(entry_line shell-chain)" > "$PIN"
record_session
run allow PreToolUse
pinned_out "no wrapper line"
case "$(uname -sm)" in
    'Linux x86_64') mine=linux_amd64 ;;
    'Linux aarch64') mine=linux_arm64 ;;
    'Darwin arm64') mine=darwin_arm64 ;;
    *) mine=darwin_amd64 ;;
esac
system_pin() {
    local program=$1
    shift
    install_fake
    printf '%s\n' "$SHELL_LINE" "export PHASE_PIN_PROGRAM=$program" "$@" "export PHASE_PIN_WRAPPER=$ZEROS" "$(entry_line shell-chain)" > "$PIN"
    record_session
    run allow PreToolUse
}
went_through() {
    today_not_run "$1"
    check "$1: the call ends well" "$rc" "0"
    check "$1: the program was asked" "$([ -e "$ARGS" ] && echo yes || echo no)" "yes"
}
system_line() { printf 'export PHASE_PIN_PROGRAM_%s=%s' "$1" "$2"; }
every_system() {
    local s
    for s in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do
        if [ "$s" = "$mine" ]; then system_line "$s" "$1"; else system_line "$s" "$2"; fi
        echo
    done
}
own=$(sha_of "$BIN")
system_pin "$ZEROS" "$(every_system "$own" "$ZEROS")"
went_through "the line of this system names the program"
OSTYPE=solaris HOSTTYPE=sparc system_pin "$ZEROS" "$(every_system "$own" "$ZEROS")"
went_through "the environment names another system"
system_pin "$own" "$(every_system "$ZEROS" "$own")"
pinned_out "only the lines of other systems name the program" pin-changed
OSTYPE=darwin26 HOSTTYPE=arm64 system_pin "$own" "$(every_system "$ZEROS" "$own")"
pinned_out "only the lines of other systems name the program, the environment says a Mac" pin-changed
OSTYPE=linux-gnu HOSTTYPE=x86_64 system_pin "$own" "$(every_system "$ZEROS" "$own")"
pinned_out "only the lines of other systems name the program, the environment says Linux" pin-changed
system_pin "$own" "$(every_system "$ZEROS" "$own" | grep -v "_$mine=")"
pinned_out "lines per system without one for this system"
system_pin "$ZEROS" "$(system_line "$mine" "$own")" "$(system_line "$mine" "$own")"
pinned_out "a system twice"
system_pin "$ZEROS" "$(every_system "$own" "$ZEROS" | sort -r)"
pinned_out "systems out of order"
system_pin "$ZEROS" "$(every_system "$own" "$ZEROS")" "$(system_line solaris_sparc "$own")"
pinned_out "an unknown system"
system_pin "$ZEROS" "$(system_line "$mine" "${own%?}")"
pinned_out "a short digest for a system"
install_fake
write_pin "$(entry_line shell-chain)"
printf '%s' "$(cat "$PIN")" > "$PIN.cut" && mv "$PIN.cut" "$PIN"
record_session
run allow PreToolUse
pinned_out "no end of line at the end"
install_fake
write_pin "$(entry_line shell-chain)"
printf '%s\0\n' "$(cat "$PIN")" > "$PIN.zero" && mv "$PIN.zero" "$PIN"
record_session
run allow PreToolUse
pinned_out "a zero byte in the pin file"
form_fault "a line per system after the wrapper" "$(system_line "$mine" "$own")" "$(entry_line shell-chain)"
install_fake
write_pin "$(entry_line group-0)" "$(entry_line group-b)" "$(entry_line shell-chain)"
run allow PreToolUse
today_not_run "a pin file with more entries"
install_fake
run allow PreToolUse
ran=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse group-b 30 'echo today' 2>/dev/null)
check "another entry of the session without its line: today's command" "$ran" "today"
install_fake
mkdir -p "$tmp/swap"
for tool in stat sha256sum shasum; do
    [ -n "$(command -v "$tool")" ] || continue
    cat > "$tmp/swap/$tool" <<SHIM
#!/bin/sh
"$(command -v "$tool")" "\$@"; rc=\$?
echo >> "$tmp/swap-$tool"
case " \$SWAP " in *" $tool.\$(wc -l < "$tmp/swap-$tool" | tr -d ' ') "*) [ ! -e "$tmp/other" ] || mv -f "$tmp/other" "$BIN" ;; esac
exit \$rc
SHIM
    chmod 755 "$tmp/swap/$tool"
done
swapped() {
    rm -f "$tmp/swap-stat" "$tmp/swap-sha256sum" "$tmp/swap-shasum" "$tmp/other-ran"
    { sed 1q "$BIN"; echo ": > '$tmp/other-ran'"; sed 1d "$BIN"; } > "$tmp/other"; chmod 755 "$tmp/other"
    SWAP=$2 PATH="$tmp/swap:$PATH" run allow PreToolUse
    today_not_run "$1"
    check "$1: the first program answered, the other never ran" "$([ -e "$ARGS" ] && echo first) $([ -e "$tmp/other-ran" ] && echo other)" "first "
}
swapped "first call, another program put there after the sum" "sha256sum.1 shasum.1"
install_fake
swapped "first call, another program put there after the second look" stat.2
install_fake
run allow PreToolUse
swapped "later call, another program put there after the comparison" "stat.1 sha256sum.1 shasum.1"
install_fake
mkdir -p "$tmp/elsewhere"
mv "$RECORDS/s-1.json" "$tmp/elsewhere/"
HIMMEL_HOOK_INTEGRITY_DIR="$tmp/elsewhere" run allow PreToolUse
today_not_run "session record in the recorder's own folder"

install_fake
run allow PreToolUse
today_not_run "first call of the pinned program"
check "the note names the digest it stands for" "$(head -n 1 "$NOTE" | cut -d' ' -f2)" "$(sha_of "$BIN")"
{ head -n 1 "$NOTE" | sed "s/$(sha_of "$BIN")/$ZEROS/; s/ $(uname -sm)\$/ Linux i686/"; sed 1d "$NOTE"; } > "$NOTE.other"
cat "$NOTE.other" > "$NOTE"
run allow PreToolUse
today_not_run "a note for another system and digest"
check "a note for another system and digest: it is written anew" "$(head -n 1 "$NOTE" | cut -d' ' -f2)" "$(sha_of "$BIN")"
zero_note() {
    sed "1s/ [0-9a-f]\{64\} / $ZEROS /" "$NOTE" > "$NOTE.new" && mv -f "$NOTE.new" "$NOTE"
    run allow PreToolUse
    today_not_run "$1"
    check "$1: it is written anew" "$(sed -n '1s/^[^ ]* \([^ ]*\) .*/\1/p' "$NOTE")" "$(sha_of "$BIN")"
}
zero_note "a note with a digest the pin does not hold"
system_pin "$ZEROS" "$(every_system "$(sha_of "$BIN")" "$ZEROS")"
zero_note "a note with the digest of another system"
pin_program
run allow PreToolUse
run allow PreToolUse
today_not_run "a later call of the same program"
sleep 0.1
chmod 700 "$BIN"
run allow PreToolUse
today_not_run "program touched after the session's first call, the same bytes"
printf '# other\n' >> "$BIN"
run allow PreToolUse
pinned_out "other program bytes after the session's first call" pin-changed
ran=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse shell-chain 30 'echo today' 2>/dev/null)
sleep 0.5
check "a changed program: today's command runs on every such call" "$ran" "today"
check "a changed program: one log line per session" "$(grep -c ' cause=pin-changed ' "$LOG" 2>/dev/null)" "1"

install_fake
rm -f "$RECORDS/s-1.json" "$LOG"
for _ in 1 2; do printf '%s' "$PAYLOAD" | bash -p "$WRAP" PreToolUse shell-chain 9 'true' > /dev/null 2>&1; done
check "behind the pin: one log line per session" "$(grep -c ' cause=pin ' "$LOG" 2>/dev/null)" "1"
install_fake

left_over() { pgrep -f "^sleep 2[789]7[.]$MARK\$" | wc -l | tr -d ' '; }
late=10; [ -n "${EPOCHREALTIME:-}" ] || late=11
for mode in child stubborn worker; do
    install_fake
    started=$SECONDS
    run "$mode" PreToolUse 180
    today_ran "program past its time, $mode"
    by=$late; [ "$mode" != stubborn ] || by=12
    check "program past its time, $mode: today's command starts inside the deadline" "$([ $((SECONDS - started)) -le "$by" ] && echo yes || echo no)" "yes"
    check "program past its time, $mode: no process is left" "$(left_over)" "0"
    pkill -f "^sleep 287[.]$MARK\$"
done
mkdir -p "$tmp/polled"
cat > "$tmp/polled/sleep" <<SHIM
#!/bin/sh
[ "\$1" != 0.1 ] || { echo >> "$tmp/polls"; [ "\$(wc -l < "$tmp/polls")" -lt 4 ] || : > "$tmp/polled-enough"; }
exec "$(command -v sleep)" "\$@"
SHIM
chmod 755 "$tmp/polled/sleep"
install_fake
POLLED="$tmp/polled-enough" MARK="$MARK" PATH="$tmp/polled:$PATH" run slow_end PreToolUse 180
today_ran "a program that takes longer than a moment to end its checks"
check "a program that takes longer than a moment to end its checks: no process is left" "$(left_over)" "0"
pkill -f "^sleep 287[.]$MARK\$"

mkdir -p "$tmp/after-jq"
printf '#!/bin/sh\nsleep 297.%s\n' "$MARK" > "$tmp/after-jq/jq"; chmod 755 "$tmp/after-jq/jq"
install_fake
started=$SECONDS
out=$(printf '%s' "$PAYLOAD" | FAKE=allow_json PATH="$tmp/after-jq:$PATH" bash -p "$WRAP" PostToolUse shell-chain 180 'echo today' 2>/dev/null)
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
mkdir -p "$tmp/hang-stat"; printf '#!/bin/sh\nsleep 277.%s\n' "$MARK" > "$tmp/hang-stat/stat"; chmod 755 "$tmp/hang-stat/stat"
install_fake
started=$SECONDS
out=$(printf '%s' "$PAYLOAD" | PATH="$tmp/hang-stat:$PATH" bash -p "$WRAP" PostToolUse shell-chain 180 'echo today' 2>/dev/null)
check "a hanging step after a call: today's command starts by second ten" "$([ $((SECONDS - started)) -le 10 ] && echo yes || echo no) $out" "yes today"
check "a hanging step after a call: no process is left" "$(left_over)" "0"

rm -f "$HOME/.himmel/phase/.tick"; mkdir -p "$HOME/.himmel/phase/.tick"
mkdir -p "$tmp/at-limit"
real_sleep=$(command -v sleep) real_mkdir=$(command -v mkdir)
cat > "$tmp/at-limit/sleep" <<SHIM
#!/bin/sh
case "\$1" in
    *.[0-9][0-9][0-9]) until [ -e "$tmp/check-begun" ]; do "$real_sleep" 0.02; done ;;
    0.3) : > "$tmp/limit-decided"; exec "$real_sleep" 5 ;;
    *) exec "$real_sleep" "\$@" ;;
esac
SHIM
cat > "$tmp/at-limit/mkdir" <<SHIM
#!/bin/sh
case "\$*" in *.himmel/log)
    : > "$tmp/check-begun"
    until [ -e "$tmp/limit-decided" ]; do "$real_sleep" 0.02; done ;;
esac
exec "$real_mkdir" "\$@"
SHIM
chmod 755 "$tmp/at-limit/sleep" "$tmp/at-limit/mkdir"
for mode in allow:0 refuse:2; do
    install_fake
    rm -f "$tmp/check-begun" "$tmp/limit-decided"
    rm -rf "$HOME/.himmel/log"
    PATH="$tmp/at-limit:$PATH" run "${mode%:*}" PostToolUse 15
    check "the limit passed while the answer was taken, ${mode%:*}" "$([ -e "$tmp/limit-decided" ] && echo yes)" "yes"
    today_not_run "answered, the report checked just past the limit, ${mode%:*}"
    check "answered, the report checked just past the limit, ${mode%:*}: the answer counts" "$rc $([ -e "$LOG" ] && echo logged || echo quiet)" "${mode#*:} quiet"
done

rmdir "$HOME/.himmel/phase/.tick"
started=$SECONDS
run hang PostToolUse 180
check "a long entry limit: the program is ended at ten seconds" "$([ $((SECONDS - started)) -le 10 ] && echo yes || echo no) $(grep -c ' cause=time ' "$LOG" 2>/dev/null)" "yes 1"

live PostToolUse record-subagent-state record-subagent-state
mkdir -p "$tmp/held"
cat > "$tmp/held/sleep" <<SHIM
#!/bin/sh
case "\$1" in
    *.[0-9][0-9][0-9]) n=0; until [ -e "$HOME/.himmel/log/answered.log" ] || [ "\$n" -ge 500 ]; do "$real_sleep" 0.02; n=\$((n + 1)); done ;;
    *) exec "$real_sleep" "\$@" ;;
esac
SHIM
chmod 755 "$tmp/held/sleep"
rm -f "$HOME/.himmel/phase/.tick"; mkdir -p "$HOME/.himmel/phase/.tick"
one_second() {
    local path=$PATH
    [ "$1" != one_silent ] || path="$tmp/held:$PATH"
    rm -f "$CALLS" "$ARGS" "$LOG" "$HOME/.himmel/log/answered.log"
    printf '%s' "$PAYLOAD" | FAKE=$1 PATH=$path bash -p -c 'unset EPOCHREALTIME; EPOCHREALTIME=1000000000.000000; . "$0" "$@"' "$WRAP" PostToolUse record-subagent-state 60 "$TODAY" > /dev/null 2>&1
}
program_started() { if [ -f "$ARGS" ]; then echo yes; else echo no; fi; }
started=$SECONDS
one_second hang
check "record-subagent-state: the program gets one second" "$([ $((SECONDS - started)) -lt 15 ] && echo yes || echo no)" "yes"
# shellcheck disable=SC2016
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]'; then
    check "record-subagent-state, a hanging program: it was started, today's command ran once" "$(program_started) $(times_run)" "yes 1"
    one_second one_silent
    check "record-subagent-state: the program was started and answered" "$(program_started) $(times_run) $(grep -cx 'entry=record-subagent-state' "$HOME/.himmel/log/answered.log" 2>/dev/null)" "yes 0 1"
else
    check "record-subagent-state on bash below 5: not started, cause time, today's command ran once" "$(program_started) $(grep -c ' entry=record-subagent-state .* cause=time ' "$LOG" 2>/dev/null) $(times_run)" "no 1 1"
fi

rmdir "$HOME/.himmel/phase/.tick"
clocked() {
    rm -f "$CALLS" "$ARGS" "$LOG"
    from=${EPOCHREALTIME/[.,]/}
    out=$(printf '%s' "$PAYLOAD" | FAKE=hang bash -p -c "$1"' . "$0" "$@"' "$WRAP" PostToolUse shell-chain 180 "$TODAY" 2>/dev/null)
    took=$(((${EPOCHREALTIME/[.,]/} - from) / 1000))
}
install_fake
if [ -n "${EPOCHREALTIME:-}" ]; then
    # shellcheck disable=SC2016
    clocked 'unset EPOCHREALTIME; EPOCHREALTIME=2000000000.000000; set -T; trap '\''[ "$BASH_COMMAND" != time_left ] || EPOCHREALTIME=1000000000.000000'\'' DEBUG;'
    check "the clock steps back during a call: the wait never exceeds its share" "$([ "$took" -le 10000 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
    mkdir -p "$tmp/slow-stat"; printf '#!/bin/sh\nsleep 3\nexec "%s" "$@"\n' "$(command -v stat)" > "$tmp/slow-stat/stat"; chmod 755 "$tmp/slow-stat/stat"
    # shellcheck disable=SC2016
    PATH="$tmp/slow-stat:$PATH" clocked 'unset EPOCHREALTIME; EPOCHREALTIME=2000000000.000000; set -T; trap '\''[ "$BASH_COMMAND" != time_left ] || { jumps=$((${jumps:-0} + 1)); [ "$jumps" -lt 2 ] || EPOCHREALTIME=1000000000.000000; }'\'' DEBUG;'
    check "the clock steps back after a slow first wait: the two waits stay within one share" "$([ "$took" -le 10000 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
    clocked 'unset EPOCHREALTIME;'
    check "a clock of whole seconds: a second is left unused" "$([ "$took" -le 9500 ] && echo yes || echo "no, $took ms") $(times_run)" "yes 1"
else
    echo "SKIP the clock rows: this bash has no EPOCHREALTIME to time them"
fi

chmod 644 "$BIN"
run allow PostToolUse
today_ran "program that cannot be run"
check "program that cannot be run: the log names the fault and its code" "$(grep -c ' cause=status status=126 ' "$LOG" 2>/dev/null)" "1"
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

out=$(trap '' XFSZ; ulimit -f 0; printf '%s' "$PAYLOAD" | bash -p "$WRAP" PostToolUse shell-chain 9 'cat; exit 7' 2>/dev/null); rc=$?
check "no file can be written: today's command gets the same call" "$out" "$PAYLOAD"
check "no file can be written: its exit code is unchanged" "$rc" "7"

head -c 300000 /dev/zero | tr '\0' a > "$tmp/long"
cksum_today=': > '"$tmp"'/ran; cksum'
refused() {
    check "$1: refused" "$rc $out" "2 "
    check "$1: today's command is not run" "$([ -e "$tmp/ran" ] && echo ran || echo not)" "not"
}
rm -f "$tmp/ran" "$LOG"
out=$(trap '' XFSZ; ulimit -f 200; command cat "$tmp/long" | bash -p "$WRAP" PostToolUse shell-chain 9 "$cksum_today" 2>/dev/null); rc=$?
refused "a write that fails mid-call"
sleep 0.3
check "a write that fails mid-call: the log has its own cause" "$(grep -c ' cause=not-kept ' "$LOG" 2>/dev/null)" "1"
rm -f "$tmp/ran"
out=$(ulimit -f 200; command cat "$tmp/long" | bash -p "$WRAP" PostToolUse shell-chain 9 "$cksum_today" 2>/dev/null); rc=$?
refused "a write that fails mid-call, the signal as it came"
out=$(trap '' XFSZ; ulimit -f 1000; command cat "$tmp/long" | FAKE=usage bash -p "$WRAP" PostToolUse shell-chain 9 'cksum' 2>/dev/null)
check "a limit above the call, the signal ignored: today's command gets every byte" "$out" "$(cksum < "$tmp/long")"
out=$(ulimit -f 1000; command cat "$tmp/long" | FAKE=usage bash -p "$WRAP" PostToolUse shell-chain 9 'cksum' 2>/dev/null)
check "a limit above the call, the signal as it came: today's command gets every byte" "$out" "$(cksum < "$tmp/long")"
{ printf 'a\0\2b'; command cat "$tmp/long"; } > "$tmp/nul"
out=$(FAKE=usage bash -p "$WRAP" PostToolUse shell-chain 9 'cksum' < "$tmp/nul" 2>/dev/null)
check "a raw NUL byte, the copy written: today's command gets the call byte for byte" "$out" "$(cksum < "$tmp/nul")"
out=$(ulimit -f 200; command cat "$tmp/nul" | bash -p "$WRAP" PostToolUse shell-chain 9 ': > '"$tmp"'/nul-ran; cksum' 2>/dev/null); rc=$?
check "a raw NUL byte, the copy not written: refused" "$rc $out" "2 "
check "a raw NUL byte, the copy not written: today's command is not run" "$([ -e "$tmp/nul-ran" ] && echo ran || echo not)" "not"
faulty() {
    mkdir -p "$tmp/$1"
    printf '#!/bin/sh\n%s\n' "$2" > "$tmp/$1/tee"
    printf '#!/bin/sh\n%s\n' "$3" > "$tmp/$1/cat"
    chmod 755 "$tmp/$1/tee" "$tmp/$1/cat"
    rm -f "$tmp/ran"
}
real_tee=$(command -v tee)
faulty cut 'head -c 10; kill -9 $$' 'head -c 10; kill -9 $$'
out=$(command cat "$tmp/long" | PATH="$tmp/cut:$PATH" bash -p "$WRAP" PostToolUse shell-chain 9 "$cksum_today" 2>/dev/null); rc=$?
refused "the write step is ended midway"
faulty read-error "head -c 100 | \"$real_tee\" \"\$@\"; exit 1" 'head -c 100; exit 1'
out=$(command cat "$tmp/long" | PATH="$tmp/read-error:$PATH" bash -p "$WRAP" PostToolUse shell-chain 9 "$cksum_today" 2>/dev/null); rc=$?
refused "the write step ends with 1 after a read error"
faulty both "head -c 250000 | \"$real_tee\" \"\$@\"; exit 1" 'head -c 250000; exit 1'
out=$(trap '' XFSZ; ulimit -f 200; command cat "$tmp/long" | PATH="$tmp/both:$PATH" bash -p "$WRAP" PostToolUse shell-chain 9 "$cksum_today" 2>/dev/null); rc=$?
refused "a failed write together with a read error"
mkdir -p "$tmp/no-cat"
for tool in bash sh mkdir rm cksum date stat awk sleep tee tr; do ln -s "$(command -v "$tool")" "$tmp/no-cat/$tool"; done
out=$(command cat "$tmp/nul" | PATH="$tmp/no-cat" bash -p "$WRAP" PostToolUse shell-chain 9 'cksum' 2>/dev/null)
check "no cat on the search path: today's command gets the call byte for byte" "$out" "$(cksum < "$tmp/nul")"
install_fake
run gone PreToolUse
check "the kept call removed before today's command, before a call: refused" "$rc $(times_run) $(grep -c 'could not be read' "$tmp/err")" "2 0 1"
run gone PostToolUse
check "the kept call removed before today's command, after a call: ends with 0" "$rc $(times_run)" "0 0"

ends() { out=$(printf '%s' "$PAYLOAD" | bash -p "$WRAP" "$1" shell-chain 30 "$2" 2>"$tmp/err"); rc=$?; }
TODAY_LOG="$HOME/.himmel/log/today.log"
for program in present absent; do
    install_fake
    rm -f "$RECORDS/s-1.json" "$TODAY_LOG"
    [ "$program" = present ] || rm -f "$BIN"
    ends PreToolUse 'echo allow-answer; exit 1'
    check "program $program, today's chain ends with 1 before a command: the command is refused" "$rc" "2"
    check "program $program: nothing it printed is an answer" "$out" ""
    check "program $program: what it printed is on stderr" "$(grep -c '^allow-answer$' "$tmp/err")" "1"
    check "program $program: one line names the code, the repair and where to do it" "$(grep -c 'ended with code 1, .*in your own terminal. If Node is missing, install it. If the hook runner is broken, restore it (this drops your own changes to these two files): git -C .* checkout HEAD -- scripts/hooks/run-hook-with-bash.js scripts/lib/run-node.sh$' "$tmp/err")" "1"
    check "program $program: the code is recorded" "$(grep -c ' entry=shell-chain event=PreToolUse status=1$' "$TODAY_LOG" 2>/dev/null)" "1"
    ends PreToolUse 'kill -9 $$'
    check "program $program, today's command ended by a signal: refused, and the line names it and the repair" "$rc $(grep -c 'signal 9 (KILL).*in your own terminal. If Node is missing, install it. If the hook runner is broken, restore it (this drops your own changes to these two files): git -C .* checkout HEAD -- ' "$tmp/err")" "2 1"
    ends PreToolUse 'echo allow-answer; no-such-program-13011'
    check "program $program, today's command ends with 127: refused, line and record, no answer" "$rc [$out] $(grep -c 'ended with code 127' "$tmp/err") $(grep -c ' status=127$' "$TODAY_LOG" 2>/dev/null)" "2 [] 1 1"
    ends PreToolUse 'cat; exit 2'
    check "program $program, today's chain ends with 2: its stdout and its call pass" "$out $rc" "$PAYLOAD 2"
    ends PreToolUse 'exit 0'
    check "program $program, today's chain ends with 0: unchanged" "$rc" "0"
    ends PreToolUse 'echo "$#"'
    check "program $program, today's command gets no argument of ours" "$out" "0"
    FAKE=status ends PostToolUse 'echo after; exit 1'
    check "program $program, after a call the code and stdout are unchanged" "$out $rc" "after 1"
done
install_fake
for code in 1 127; do
    rm -f "$ARGS" "$TODAY_LOG"
    FAKE=refuse_plain ends PreToolUse "echo allow-answer; exit $code"
    check "a refusal the launcher can't take, then today's command ends with $code: refused, no answer" "$rc [$out] $([ -e "$ARGS" ] && echo asked) $(grep -c 'no answer, so the call is refused' "$tmp/err")" "2 [] asked 1"
    check "a refusal the launcher can't take, then an end with $code: the code is recorded" "$(grep -c " entry=shell-chain event=PreToolUse status=$code\$" "$TODAY_LOG" 2>/dev/null)" "1"
    FAKE=status ends PreToolUse "exit $code"
    check "a fault that is no refusal, then today's command ends with $code: refused" "$rc" "2"
done
FAKE=refuse_plain ends UserPromptSubmit 'exit 1'
check "a refusal the launcher can't take, then an odd end, on a prompt: refused" "$rc" "2"
FAKE=refuse_plain ends PreToolUse 'exit 0'
check "a refusal the launcher can't take: today's command decides" "$rc" "0"

ONE=PreToolUse.one
one_pin() {
    local d="$CLAUDE_PROJECT_DIR/scripts/himmel/phase"
    live PreToolUse "${ONE#PreToolUse.}" "$ONE"
    write_pin "export PHASE_PIN_ENTRY='$ONE $(sha_of "$d/$ONE.json") $(sha_of "$d/$ONE.checks")'"
    rm -f "$NOTE"
}
one() {
    rm -f "$CALLS" "$SEEN" "$ARGS" "$LOG"
    out=$(printf '%s' "$PAYLOAD" | FAKE=$1 bash -p "$WRAP" PreToolUse "$ONE" "${2:-30}" "${3:-$TODAY}" 2>"$tmp/err"); rc=$?
    sleep 0.3
}
install_fake
one_pin
one one_allow
check "a live single check: its allow passes byte for byte" "$rc [$out] $(times_run)" "0 [plain] 0"
check "a live single check: the program is told its time left" "$(grep -cE -- '--left-ms [0-9]+$' "$ARGS")" "1"
check "a live single check before a call: the program receives that event" "$(grep -c -- ' --event PreToolUse ' "$ARGS")" "1"
echo changed >> "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh"
one one_allow
check "a listed check changed after the session's first call: today's command runs once, the program not started" "$(times_run) $([ -e "$ARGS" ] && echo started)" "1 "
check "a listed check changed after the session's first call: the log says so" "$(grep -c ' cause=list-behind ' "$LOG" 2>/dev/null)" "1"
rm -f "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh"
one_pin
one one_refuse
check "a live single check: a refusal adds no word" "$rc [$out$(cat "$tmp/err")]" "2 []"
one one_end
check "a live single check that ended with 7: refused, nothing on stdout, the text on stderr" "$rc [$out] $(grep -c '^said$' "$tmp/err") $(times_run)" "2 [] 1 0"
for code in 0 2 7; do
    one why 30 "exit $code"
    check "a live single check whose program gives no answer (44), then today's command ends with $code: today's 0 or 2 decides, the rest is refused" "$rc $([ -e "$ARGS" ] && echo asked)" "$([ "$code" = 0 ] && echo 0 || echo 2) asked"
done

not_live() {
    local code
    for code in 0 1 2 126; do
        one one_allow 30 "echo run >> \"\$CALLS\"; echo today-out; exit $code"
        case "$code" in
            0|2) check "$1, today ends $code: as today, the program not started" "$rc [$out] $(times_run) $([ -e "$ARGS" ] && echo started)" "$code [today-out] 1 " ;;
            *) check "$1, today ends $code: refused, stdout empty" "$rc [$out] $(times_run) $([ -e "$ARGS" ] && echo started)" "2 [] 1 " ;;
        esac
    done
    one one_allow 30 'kill -9 $$'
    check "$1, today ended by a signal: refused" "$rc" "2"
    check "$1: log lines for the list" "$(grep -c ' cause=list' "$LOG" 2>/dev/null || echo 0)" "${2:-0}"
}
rm -f "$LIVE"; not_live "no list"
one_pin; sed 's/ one / other /' "$LIVE" > "$tmp/l"; cat "$tmp/l" > "$LIVE"; not_live "not in the list"
one_pin; sed 's/^PreToolUse/PermissionRequest/' "$LIVE" > "$tmp/l"; cat "$tmp/l" > "$LIVE"; not_live "the name on another event"
one_pin; chmod 620 "$LIVE"; not_live "a list others can write" 1
one_pin; mv "$LIVE" "$tmp/real"; ln -s "$tmp/real" "$LIVE"; not_live "a list that is a link" 1
rm -f "$LIVE"; one_pin; printf 'PreToolUse half' >> "$LIVE"; not_live "a list with half a line" 1
one_pin; echo changed >> "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh"; not_live "a check file changed since its comparison" 1
rm -f "$CLAUDE_PROJECT_DIR/scripts/hooks/one.sh"
one_pin; sed "s/ $(sha_of "$BIN") / $ZEROS /" "$LIVE" > "$tmp/l"; cat "$tmp/l" > "$LIVE"; not_live "a line of another program" 1

install_fake; one_pin
one child 180
check "the program ended while its check sleeps: today's command ran once, nothing left" "$(times_run) $(left_over)" "1 0"
mkdir -p "$tmp/slow-in"
printf '#!/bin/sh\nsleep 0.3\nexec /bin/cat "$@"\n' > "$tmp/slow-in/cat"; chmod 755 "$tmp/slow-in/cat"
big=$(head -c 2000000 /dev/zero | tr '\0' a)
for hung in jq awk date; do
    install_fake; one_pin
    mkdir -p "$tmp/one-$hung"; printf '#!/bin/sh\nsleep 297.%s\n' "$MARK" > "$tmp/one-$hung/$hung"; chmod 755 "$tmp/one-$hung/$hung"
    started=$SECONDS
    out=$(printf '{"session_id":"s-1","x":"%s"}' "$big" | PATH="$tmp/one-$hung:$tmp/slow-in:$PATH" FAKE=hang bash -p "$WRAP" PreToolUse "$ONE" 30 'wc -c; exit 2' 2>/dev/null); rc=$?
    check "a single check, a 2 MB call and a hanging $hung: today's command gets all of it, on time" "$rc ${out//[!0-9]/} $([ $((SECONDS - started)) -le 6 ] && echo yes || echo "no, $((SECONDS - started))")" "2 $((${#big} + 27)) yes"
    pkill -f "^sleep 297[.]$MARK\$"
done
ONE=read-checks
install_fake; one_pin
told() {
    rm -f "$ARGS"
    # shellcheck disable=SC2016
    printf '%s' "$PAYLOAD" | FAKE=one_allow bash -p -c 'unset EPOCHREALTIME; EPOCHREALTIME=1000000000.000000; . "$0" "$@"' "$1" PreToolUse read-checks 180 "$TODAY" > /dev/null 2>&1
    sed -n 's/.*--left-ms \([0-9][0-9]*\)$/\1/p' "$ARGS" 2>/dev/null
}
counted() {
    HIMMEL_TREE="$1" node --input-type=module -e '
const at = (file) => import(process.env.HIMMEL_TREE + "/scripts/" + file);
const { readFileSync } = await import("node:fs");
const table = JSON.parse(readFileSync(process.argv[1], "utf8")).hooks.PreToolUse;
const { shareSeconds } = await at("himmel/phase-share.mjs");
const { checkTimeMs } = await at("himmel/go-phase.mjs");
const { readPhaseEntry } = await at("hooks/wire-hook-bash.mjs");
console.log(shareSeconds("PreToolUse", "read-checks", 180), checkTimeMs("PreToolUse", "read-checks", 180), readPhaseEntry(table.find((e) => e.matcher === "Read|Grep").hooks[0].command).declared);
' "$HERE/fixtures/go-phase/hooks.chain.expected.json"
}
moved="$tmp/moved/scripts"
mkdir -p "$moved/himmel" "$moved/hooks"
cp -R "$HERE/../lib" "$moved/"
cp -R "$HERE/phase" "$HERE/phase-share.mjs" "$HERE/go-phase.mjs" "$HERE/registry-effective.mjs" "$moved/himmel/"
cp "$HERE/../hooks/wire-hook-bash.mjs" "$HERE/../hooks/hook-integrity.js" "$moved/hooks/"
sed 's/ read-checks=2-10 / read-checks=2-7 /' "$HERE/phase-entry.sh" > "$moved/himmel/phase-entry.sh"
check "read-checks: the generator and the wirer count ten seconds" "$(counted "$HERE/../..")" "10 9500 192"
check "read-checks: with seven in that one line, the generator and the wirer count seven" "$(counted "$tmp/moved")" "7 6500 189"
sed 's/ read-checks=2-10 / read-checks=2-10 read-checks=2-7 /' "$HERE/phase-entry.sh" > "$moved/himmel/phase-entry.sh"
check "read-checks: a line that names it twice is refused" "$(counted "$tmp/moved" 2>&1 | grep -c '^Error: .*names one entry twice')" "1"
sed 's/ read-checks=2-10 / read-checks=2-7 /' "$HERE/phase-entry.sh" > "$moved/himmel/phase-entry.sh"
# shellcheck disable=SC2016
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]'; then
    check "read-checks: the program is told ten seconds" "$(told "$WRAP")" "10000"
    check "read-checks: with seven in that one line, the program is told seven" "$(told "$moved/himmel/phase-entry.sh")" "7000"
else
    told_ms=$(told "$WRAP")
    check "read-checks on bash below 5: the program is told more than seven seconds, one is left unused" "$([ "${told_ms:-0}" -gt 7000 ] && [ "$told_ms" -le 9000 ] && echo yes || echo "no, ${told_ms:-nothing}")" "yes"
fi
started=$SECONDS
one hang 180
took=$((SECONDS - started))
check "read-checks: a program that gives no answer is stopped after ten seconds, then today's command decides" "$rc [$out] $(times_run) $([ "$took" -ge 8 ] && [ "$took" -le 12 ] && echo yes || echo "no, $took s")" "2 [today-out] 1 yes"
ONE=PreToolUse.one
rm -f "$LIVE"
install_fake

copies() { find "$HOME/.himmel/phase" -path '*/.call.*/himmel' | wc -l | tr -d ' '; }
stopped() {
    printf '%s' "$PAYLOAD" | FAKE=hang bash -p "$WRAP" "$1" shell-chain 30 'true' > /dev/null 2>&1 &
    local wrapper=$!
    sleep 2
    copied=$(copies)
    kill -TERM "$wrapper"
    wait "$wrapper"
    rc=$?
}
stopped PreToolUse
check "wrapper told to stop on a blocking event: exit 2" "$rc" "2"
check "wrapper told to stop on a blocking event: its copy was there until then" "$copied" "1"
stopped PostToolUse
check "wrapper told to stop elsewhere: exit 0" "$rc" "0"

no_copy() {
    local i=0
    while [ "$(copies)" != 0 ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    check "$1: no copy of the program is left" "$(copies)" "0"
}
no_copy "told to stop"
install_fake
run allow PreToolUse
no_copy "after an answer"
run refuse PreToolUse
no_copy "after a refusal"
# shellcheck disable=SC2016  # expanded by the shell that runs today's command
ran=$(printf '%s' "$PAYLOAD" | FAKE=status bash -p "$WRAP" PreToolUse shell-chain 30 'find "$HOME/.himmel/phase" -path "*/.call.*/himmel" | wc -l | tr -d " "' 2>/dev/null)
check "after a fault: the copy is gone before today's command starts" "$ran" "0"
mkdir -p "$tmp/no-copy" "$tmp/no-start"
printf '#!/bin/sh\nexit 1\n' > "$tmp/no-copy/cp"
cat > "$tmp/no-start/cp" <<SHIM
#!/bin/sh
"$(command -v cp)" "\$@" && for to in "\$@"; do :; done && chmod 600 "\$to"
SHIM
chmod 755 "$tmp/no-copy/cp" "$tmp/no-start/cp"
PATH="$tmp/no-copy:$PATH" run allow PreToolUse
pinned_out "the program cannot be copied" pin-changed
PATH="$tmp/no-start:$PATH" run allow PreToolUse
pinned_out "the copy cannot be started" status
install_fake
left=$HOME/.himmel/phase/.call
mkdir -p "$left.99999999.1" "$left.99999998.2" "$left.$$.3" "$left.99999999.1.kept"
: > "$left.99999999.1/himmel"
: > "$left.99999999.1.late"
touch -t 202601010000 "$left.99999999.1" "$left.99999999.1.late" "$left.$$.3" "$left.99999999.1.kept"
run allow PreToolUse
today_not_run "a folder of a killed call stands there"
check "a session's first call removes the old folder of a killed call, not a new one, not one whose call still runs and not one with another name" "$([ -e "$left.99999999.1" ] || [ -e "$left.99999999.1.late" ] || echo gone) $([ -e "$left.99999998.2" ] && echo new) $([ -e "$left.$$.3" ] && echo runs) $([ -e "$left.99999999.1.kept" ] && echo named)" "gone new runs named"
rm -rf "$left.99999998.2" "$left.$$.3" "$left.99999999.1.kept"

out=$(bash -p "$WRAP" PreToolUse shell-chain 9 <<< "$PAYLOAD" 2>/dev/null); check "no command given, blocking event: exit 2" "$?" "2"
out=$(bash -p "$WRAP" PostToolUse shell-chain 9 <<< "$PAYLOAD" 2>/dev/null); check "no command given elsewhere: exit 0" "$?" "0"

install_fake
run allow PreToolUse
check "the chain before a call is told its time" "$(grep -cE -- '--left-ms [0-9]+$' "$ARGS")" "1"
run allow PostToolUse
check "an entry after a call is told no time" "$(grep -c -- '--report ' "$ARGS") $(grep -c -- '--left-ms' "$ARGS")" "1 0"

install_fake
mkdir -p "$tmp/swap-git"
# shellcheck disable=SC2016
printf '#!/bin/sh\n"%s" "$@"; rc=$?\ncase "$*" in *hash-object*pin*) echo other > "%s" ;; esac\nexit $rc\n' "$(command -v git)" "$PIN" > "$tmp/swap-git/git"
chmod 755 "$tmp/swap-git/git"
PATH="$tmp/swap-git:$PATH" run allow PreToolUse
today_not_run "a pin file changed after it was hashed: the digests are those of the hashed bytes"

install_fake
export PROBE="$tmp/probe.sh" PROBED="$tmp/probed"
# shellcheck disable=SC2016
printf '%s\n' 'echo "$PATH"; command -v bash; echo "$BASH_VERSION"' > "$PROBE"
printf '%s\n' 'require("child_process").execFileSync("bash", [process.env.PROBE], { stdio: "inherit" })' > "$tmp/probe.js"
install_fake
live PostToolUse one PostToolUse.one
idx="$CLAUDE_PROJECT_DIR/scripts/himmel/phase/PostToolUse.one.json"
one_after() { rm -f "$CALLS" "$ARGS" "$LOG"; printf '%s' "$PAYLOAD" | FAKE=one_allow bash -p "$WRAP" PostToolUse PostToolUse.one 30 "$TODAY" > /dev/null 2>&1; sleep 0.3; }
mv "$idx" "$tmp/idx"
one_after
check "no index at the first call after: today's command, the program not started" "$(times_run) $([ -e "$ARGS" ] && echo started)" "1 "
mv "$tmp/idx" "$idx"
one_after
check "the index back: the program is started again" "$([ -e "$ARGS" ] && echo started)" "started"
cp "$idx" "$tmp/idx"
echo '{"changed":1}' > "$idx"
one_after
check "an index changed after the session's first call: today's command, the program not started" "$(times_run) $([ -e "$ARGS" ] && echo started)" "1 "
mv "$tmp/idx" "$idx"

for shell in sh dash; do
    command -v "$shell" > /dev/null 2>&1 || continue
    # shellcheck disable=SC2016
    today_sees=$("$shell" -c 'command -p sh "$0" "$1" < /dev/null' "$HERE/../lib/run-node.sh" "$tmp/probe.js" 2>&1)
    # shellcheck disable=SC2016
    printf '%s' "$PAYLOAD" | FAKE=path "$shell" -c 'command -p sh -c '\''exec bash -p "$0" "$@"'\'' "$0" "$@"' "$WRAP" PreToolUse shell-chain 30 true > /dev/null 2>&1
    check "under $shell: a check sees today's PATH, bash and version through the program" "$(cat "$PROBED.new" 2>/dev/null)" "$today_sees"
    rm -f "$PROBED.new"
done

head=''
on_git() { GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid git -C "$CLAUDE_PROJECT_DIR" "$@"; }
to_main() {
    on_git add -A scripts
    head=$(on_git commit-tree "$(on_git write-tree)" ${head:+-p "$head"} -m t)
    on_git update-ref refs/heads/main "$head"
}
pin_blob() { git hash-object --no-filters "$PIN"; }
anchored() {
    rm -f "$RECORDS/s-1.json"
    printf '{"anchor_ref":"refs/heads/main","anchor":"%s","git_dir":"%s","pins":{%s}}' "$head" "$CLAUDE_PROJECT_DIR/.git" "$1" > "$RECORDS/s-1.json"
}
new_pin() {
    local name
    printf '%s\n' "$SHELL_LINE" "export PHASE_PIN_PROGRAM=$(sha_of "$BIN")" "export PHASE_PIN_WRAPPER=$ZEROS" > "$PIN"
    for name in "$@"; do printf '%s\n' "$(entry_line "$name")" >> "$PIN"; done
}
rm -f "$RECORDS/s-1.json"
install_fake
on_git init -q
on_git symbolic-ref HEAD refs/heads/main
to_main
anchored "\"scripts/hooks/lib/phase-pin.sh\":\"$(pin_blob)\""
run allow PreToolUse
today_not_run "the session's first call, on the pin file it began with"
new_pin group-b shell-chain
to_main
run allow PreToolUse
today_not_run "a new pin file that main has"
check "a new pin file that main has: the program is started" "$([ -e "$ARGS" ] && echo yes || echo no)" "yes"
check "a new pin file that main has: the session record holds its sum" "$(jq -r '.pins["scripts/hooks/lib/phase-pin.sh"]' < "$RECORDS/s-1.json")" "$(pin_blob)"
run allow PreToolUse
today_not_run "a later call on the new pin file"
new_pin group-0 group-b shell-chain
run allow PreToolUse
pinned_out "a pin file that main does not have"
on_git worktree add -q --detach "$tmp/linked" main
cp "$PIN" "$tmp/linked/scripts/hooks/lib/phase-pin.sh"
rm -f "$CALLS" "$SEEN" "$ARGS" "$LOG"
out=$(cd "$tmp/linked" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$tmp/linked" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 FAKE=allow bash -p "$WRAP" PreToolUse shell-chain 30 "$TODAY" 2>"$tmp/err"); rc=$?
err=$(cat "$tmp/err")
pinned_out "a pin file that main does not have, with the maintainer bypass set"
new_pin group-b shell-chain
printf '# other\n' >> "$BIN"
run allow PreToolUse
pinned_out "other program bytes under an unchanged pin file" pin-changed
anchored ''
new_pin group-b shell-chain
run allow PreToolUse
pinned_out "a session record without a sum of the pin file"
rm -f "$RECORDS/s-1.json"

install_fake
rm -f "$RECORDS/s-1.json"; pin_program
run allow PreToolUse
mkdir -p "$tmp/seen-tools"
for tool in git jq sha256sum shasum awk sleep; do
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$tool" "$tmp/tools" "$(command -v "$tool")" > "$tmp/seen-tools/$tool"
    chmod 755 "$tmp/seen-tools/$tool"
done
later() { rm -f "$tmp/tools"; PATH="$tmp/seen-tools:$PATH" run allow PreToolUse; }
used() { if grep -qx "$1" "$tmp/tools" 2>/dev/null; then echo yes; else echo no; fi; }
later
today_not_run "a later call of the proven program"
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]'; then
    check "a later call of the proven program: one sum, no git, jq, awk or sleep" "$(sed 's/^sha.*sum$/sum/' "$tmp/tools" 2>/dev/null)" "sum"
fi
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]' && [ "$(uname -s)" = Linux ]; then
    mkdir -p "$tmp/counted"
    for tool in git jq sha256sum awk sleep cat stat cmp mkdir rm mv date cp find; do
        printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$tool" "$tmp/count" "$(command -v "$tool")" > "$tmp/counted/$tool"
        chmod 755 "$tmp/counted/$tool"
    done
    counted_call() { printf '%s' "$PAYLOAD" | FAKE=allow PATH="$tmp/counted:$PATH" bash -p "$WRAP" PreToolUse shell-chain 30 "$TODAY" > /dev/null 2>&1; sleep 0.5; }
    counted_call
    rm -f "$tmp/count" "$CALLS" "$HOME/.himmel/log/answered.log"
    counted_call
    check "the counted call was answered by the program, not by today's command" "$(answered) $(times_run)" "1 0"
    n=$(wc -l < "$tmp/count" | tr -d ' ')
    echo "programs of a later call: $n ($(tr '\n' ' ' < "$tmp/count"))"
    check "a later call of the proven program: at most 6 counted programs" "$([ "$n" -le 6 ] && echo yes || echo "no, $n")" "yes"
fi
if [ "$(id -u)" != 0 ] && [ -p "$HOME/.himmel/phase/.tick" ]; then
    chmod 000 "$HOME/.himmel/phase/.tick"
    run allow PreToolUse
    today_not_run "a watchdog pipe that cannot be opened: the wait keeps its time"
    chmod 600 "$HOME/.himmel/phase/.tick"
fi
PAYLOAD='{"cwd":"/","session_id":"s-1","tool_name":"Bash"}' later
check "the session id not first: read by jq as before" "$(used jq) $(times_run)" "yes 0"
sleep 1.1; touch "$RECORDS/s-1.json"
later
check "a session record written since the note: the whole check again" "$(used git) $(times_run)" "yes 0"
later
check "and the call after it is short again" "$(used git)" "no"
printf '# more\n' >> "$PIN"
later
pinned_out "a pin file changed after the note"
pin_program; run allow PreToolUse
rm -f "$RECORDS/s-1.json"
later
pinned_out "a session record removed after the note"

for script in "$WRAP" "$HERE/phase-program.sh"; do
    check "/bin/bash reads ${script##*/} whole" "$(/bin/bash -n "$script" 2>&1; echo $?)" "0"
done

pin_program
verdict_rc() {
    printf '%s' "$PAYLOAD" | FAKE=$1 HIMMEL_ENTRY_VERDICT=1 bash -p "$WRAP" PreToolUse shell-chain 30 "$2" > /dev/null 2>"$tmp/err"
    echo $?
}
check "asked for a verdict, an allowed call ends 90" "$(verdict_rc allow true)" "90"
check "asked for a verdict, a refused call ends 2" "$(verdict_rc refuse true)" "2"
rm -f "$BIN"
check "asked for a verdict, today's command allowing ends 90" "$(verdict_rc allow true)" "90"
runner="$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"
# shellcheck disable=SC2016
uses=': "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"; exit "${RUN_NODE_VERDICT:+${SAYS-90}}"'
mkdir -p "${runner%/*}"
: > "$runner"
check "an empty runner file refuses the call" "$(verdict_rc allow "$uses")" "2"
check "and says so" "$(grep -c 'the hook runner is empty or missing' "$tmp/err")" "1"
echo '//' > "$runner"
check "a runner file with content runs" "$(verdict_rc allow "$uses")" "90"
check "a runner that says 92: refused, nothing added to its text" "$(SAYS=92 verdict_rc allow "$uses") $(grep -c . "$tmp/err")" "2 0"
for pair in 91:1 0:0 2:2; do
    check "a runner that ends with ${pair%:*}: refused, the line says it is no answer" "$(SAYS=${pair%:*} verdict_rc allow "$uses") $(grep -c "ended with code ${pair#*:}, which is no answer" "$tmp/err")" "2 1"
done

whole="$tmp/whole \$draft"
mkdir -p "$whole/scripts" "$whole/.claude" "$tmp/no-node"
cp -R "$HERE/../hooks" "$HERE/../lib" "$HERE/../himmel" "$HERE/../guardrails" "$HERE/../harnesses" "$whole/scripts/"
cp "$HERE/../../.claude/settings.json" "$whole/.claude/"
git -C "$whole" init -q
git -C "$whole" add -A
git -C "$whole" -c user.name=t -c user.email=t@example.invalid commit -qm t
for tool in bash sh cat jq mkdir rm sed awk stat sleep date grep tr head tail dirname basename uname kill mv cmp env ls cut wc; do ln -s "$(command -v "$tool")" "$tmp/no-node/$tool"; done
wired=$(jq -r '.hooks.PreToolUse[].hooks[].command // empty | select(contains("PreToolUse shell-chain "))' "$whole/.claude/settings.json")
wired_call() {
    printf '{"session_id":"s-9","hook_event_name":"PreToolUse","tool_name":"%s","cwd":"%s","tool_use_id":"t1","tool_input":{"%s":"%s"}}' "${kind:-Bash}" "$whole" "${field:-command}" "$1" |
        (cd "$whole" && PATH="${2:-$PATH}" CLAUDE_PROJECT_DIR="$whole" /bin/sh -c "$wired") > /dev/null 2>"$tmp/err"
    rc=$?
}
repair_said() { grep -c 'in your own terminal. If Node is missing, install it. If the hook runner is broken, restore it (this drops your own changes to these two files): git -C .* checkout HEAD -- scripts/hooks/run-hook-with-bash.js scripts/lib/run-node.sh$' "$tmp/err"; }
wired_call 'echo hi'
check "the wired entry, whole: a harmless call passes" "$rc" "0"
rm -f "$whole/scripts/lib/run-node.sh"
wired_call 'echo hi' "$tmp/no-node"
check "the wired entry, run-node.sh missing and no Node: refused, with the repair" "$rc $(repair_said)" "2 1"
printf 'throw new Error("broken")\n' > "$whole/scripts/hooks/run-hook-with-bash.js"
wired_call 'echo hi'
check "the wired entry, run-node.sh missing and a crashing runner: refused, with the repair" "$rc $(repair_said)" "2 1"
git -C "$whole" add -A
(cd "$tmp" && sh -c "$(grep -o 'git -C .* checkout HEAD -- .*' "$tmp/err")") > /dev/null 2>&1; rc=$?
check "the named repair, typed as it stands in another folder, brings both files back, staged damage too" "$rc [$(git -C "$whole" status --porcelain -- scripts)]" "0 []"
wired_call 'echo hi'
check "the wired entry after the named repair: a harmless call passes again" "$rc" "0"

cut_short() {
    git -C "$whole" checkout -q HEAD -- scripts
    for file in "$@"; do head -n 1 "$HERE/../../$file" > "$whole/$file"; done
}
cut_short scripts/lib/run-node.sh
wired_call 'echo hi'
check "the wired entry, run-node.sh cut to its first line: refused, with the repair" "$rc $(repair_said)" "2 1"
head -n "$(grep -n '_why" in$' "$HERE/../lib/run-node.sh" | cut -d: -f1)" "$HERE/../lib/run-node.sh" > "$whole/scripts/lib/run-node.sh"
wired_call 'echo hi'
check "the wired entry, run-node.sh cut in the middle of a block: refused, with the repair" "$rc $(repair_said)" "2 1"
cut_short scripts/hooks/run-hook-with-bash.js
rm -f "$whole/scripts/lib/run-node.sh"
wired_call 'echo hi'
check "the wired entry, run-node.sh missing and the runner cut to its first line: refused, with the repair" "$rc $(repair_said)" "2 1"
git -C "$whole" checkout -q HEAD -- scripts
rm -f "$whole/scripts/lib/run-node.sh"
wired_call 'echo hi'
check "the wired entry, only run-node.sh missing: the checks run and a harmless call passes" "$rc" "0"
wired_call 'git push --force origin main'
check "the wired entry, only run-node.sh missing: a refused call stays refused by its check" "$rc $(grep -c 'block-destructive-commands: ' "$tmp/err")" "2 1"

shell_entry=$wired
while read -r entry kind field harmless denied; do
    wired=$(jq -r --arg m "$entry" --arg k "$kind" '.hooks.PreToolUse[] | select(.matcher | startswith($m)) | select(.matcher as $e | $k | test("^(" + $e + ")$")) | .hooks[0].command' "$whole/.claude/settings.json")
    git -C "$whole" checkout -q HEAD -- scripts
    wired_call "$harmless"
    check "the $entry entry, whole: a harmless $kind call passes" "$rc" "0"
    case $entry in
        Read*) wired_call "$whole/.env" ;;
        mcp__) kind=mcp__claude_ai_Gmail__send_message; wired_call made-up ;;
    esac
    check "the $entry entry, whole: $denied refuses a $kind call" "$rc $(grep -c "$denied" "$tmp/err" | sed 's/^[1-9][0-9]*$/named/')" "2 named"
    cut_short scripts/lib/run-node.sh
    wired_call "$harmless"
    check "the $entry entry, run-node.sh cut to its first line: refused, with the repair" "$rc $(repair_said)" "2 1"
    rm -f "$whole/scripts/lib/run-node.sh"
    wired_call "$harmless" "$tmp/no-node"
    check "the $entry entry, run-node.sh missing and no Node: refused, with the repair" "$rc $(repair_said)" "2 1"
    printf 'throw new Error("broken")\n' > "$whole/scripts/hooks/run-hook-with-bash.js"
    wired_call "$harmless"
    check "the $entry entry, run-node.sh missing and a crashing runner: refused, with the repair" "$rc $(repair_said)" "2 1"
done <<'ENTRIES'
Read|Grep Read file_path README.md block-read-secrets
Read|Grep Grep path scripts block-read-secrets
mcp__ mcp__claude_ai_Gmail__untrash_message message_id made-up mcp-policy
ENTRIES
unset kind field
wired=$shell_entry
git -C "$whole" checkout -q HEAD -- scripts
cat > "$whole/scripts/hooks/auto-approve-safe-bash.sh" <<'APPROVE'
#!/usr/bin/env bash
echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'
APPROVE
wired_call 'echo hi'
check "the wired entry, a call the automatic approval allows: passes" "$rc" "0"
printf '#!/usr/bin/env bash\nexit 1\n' > "$whole/scripts/hooks/block-whole-disk-search.sh"
wired_call 'echo hi'
check "the wired entry, the whole-disk check breaks after the automatic approval: refused, and named" "$rc $(grep -c 'DENY block-whole-disk-search.sh' "$tmp/err")" "2 1"

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
