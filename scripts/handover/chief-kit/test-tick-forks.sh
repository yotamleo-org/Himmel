#!/usr/bin/env bash
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, suite locks, and claudex/konsole); this Bash 3.2 suite
# exercises that platform-specific script.
# shellcheck disable=SC2154  # fails is set by the sourced tick-test-fixture.sh
# test-tick-forks.sh -- the per-document loops of a tick fork a bounded number of external
# commands, however many documents they walk: the inbox summary loop, the open-PR loop and the
# release-state read. A counting shim on PATH logs every call of the commands those loops used
# to run per document; a row adds documents and compares the log, so a cut that comes back
# shows as a count, not as a timing. A tick also forks in poll loops that run a varying number
# of times, so a count is the least of three ticks, the first of which fills the state files a
# later one only reads. Each row first pins the output (the field still prints what it did),
# then the budget.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
at_most() { if [ "$2" -le "$3" ]; then pass "$1"; else fail "$1 (got $2, budget $3)"; fi; }

REAL_GREP="$(command -v grep)"
FORK_NAMES="wc tr cat tail stat sed grep head awk date python3"
mkdir -p "$W/fk"
for n in $FORK_NAMES; do
    real="$(command -v "$n")"
    # shellcheck disable=SC2016  # $FORK_LOG and $@ expand in the generated shim, not here
    printf '#!/usr/bin/env bash\necho %s >> "$FORK_LOG"\nexec %s "$@"\n' "$n" "$real" > "$W/fk/$n"
    chmod +x "$W/fk/$n"
done
export FORK_LOG="$W/forks.log"

tick_counted() {
    local n i best="" bout=""
    for i in 1 2 3; do
        : > "$FORK_LOG"
        out="$(PATH="$W/fk:$PATH" bash "$SUT" 2>/dev/null | sed 's/ reads=[^ ]*//')"
        n="$("$REAL_GREP" -c '' "$FORK_LOG")"
        if [ -z "$best" ] || [ "$n" -lt "$best" ]; then best="$n"; bout="$out"; fi
    done
    out="$bout"; nforks="$best"
}

tick_counted
base_out="$out"; base_forks="$nforks"
at_most 'control: the counting shim sees the tick fork (a zero count would pass every budget below)' 1 "$base_forks"
case "$base_out" in *' inbox=N61:10/4'*) pass 'control: the base tick lists the unread fixture inbox' ;; *) fail "control: base inbox= (out='$base_out')" ;; esac

for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    printf 'read %s\n' "$i" > "$W/handover/inbox/R$i.md"
    printf '%s\n' "$(wc -c < "$W/handover/inbox/R$i.md" | tr -d '[:space:]')" > "$W/handover/inbox/.cursor/R$i"
done
tick_counted
read_out="$out"; read_forks="$nforks"
same 'read inboxes change no field of the tick line' "$read_out" "$base_out"
at_most 'a read inbox forks no external command of its own (12 more inboxes, under 12 more calls; the loop forked 3 each)' "$((read_forks - base_forks))" 11

for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'hello\n' > "$W/handover/inbox/U$i.md"; done
printf 'hello\n' > "$W/handover/inbox/W1
9 W2.md"
printf 'hello\n' > "$W/handover/inbox/C1.md"
printf '3\0zz\n' > "$W/handover/inbox/.cursor/C1"
tick_counted
unread_out="$out"; unread_forks="$nforks"
same 'every unread inbox is listed with its size and cursor, one named with a newline and one whose cursor file holds a NUL included' "$(printf '%s\n' "$unread_out" | tr ',' '\n' | "$REAL_GREP" -c ':6/0')" 14
at_most 'an unread inbox forks at most 3 external commands (the tail, its label; 12 calls of slack for poll noise)' "$((unread_forks - read_forks))" 54

eval "$(sed -n '/^tick_read_text() {$/,/^}$/p' "$SUT")"
# shellcheck disable=SC2034  # root is read by the function eval'd above
root="$W/handover"
printf '7\n\n' > "$W/handover/inbox/.cursor/T1"
printf 'outside\n' > "$W/outside.txt"
printf 'outside\n' > "$W/handover/outside.txt"
tick_read_text got "$W/handover/inbox/.cursor/T1"; rc_in=$?
same 'tick_read_text reads a file under the inbox without its trailing newlines' "$rc_in:$got" '0:7'
tick_read_text got2 "$W/outside.txt"; rc_out=$?
same 'tick_read_text refuses a path outside the inbox' "$rc_out:${got2:-}" '1:'
tick_read_text got3 "$W/handover/inbox/../outside.txt"; rc_dd=$?
same 'tick_read_text refuses a path that climbs out of the inbox with ..' "$rc_dd:${got3:-}" '1:'

more_rows=""
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do more_rows="${more_rows}70$i\\tfix/ZZZ-70$i-x\\tfalse\\tme\\tfalse\\t2026-01-01T00:00:00Z\\n"; done
one_row='5001\tfix/ZZZ-5001-x\tfalse\tme\tfalse\t2026-01-01T00:00:00Z\n'
STUB_PR_ROWS="$one_row" tick_counted
pr1_out="$out"; pr1_forks="$nforks"
STUB_PR_ROWS="$one_row$more_rows" tick_counted
pr13_out="$out"; pr13_forks="$nforks"
same 'one unowned PR is listed' "$(printf '%s\n' "$pr1_out" | sed -n 's/.* unowned-prs=\([^ ]*\).*/\1/p' | tr ',' '\n' | "$REAL_GREP" -c '^#')" 1
same 'thirteen unowned PRs are all listed' "$(printf '%s\n' "$pr13_out" | sed -n 's/.* unowned-prs=\([^ ]*\).*/\1/p' | tr ',' '\n' | "$REAL_GREP" -c '^#')" 13
at_most 'an unowned PR forks at most 2 external commands (its two clock reads; 12 calls of slack for poll noise)' "$((pr13_forks - pr1_forks))" 36

printf '%s\n' '{"status":"OK","release":"R1","requests":{"open":["Q-1"],"oldest_open":"2026-01-01T00:00:00Z","claimed":[]},"lease":null,"inputs":{},"unfinished_rulings":[{"key":"ZZZ-1","ruling":"R-1","status":"blocked"}],"refused_asks":[{"key":"ZZZ-2","ruling":"R-2","reason":"no","asks_operator":true}],"priority_review":[{"key":"ZZZ-3"}],"chief_placements":[{"key":"ZZZ-4","ruling":"R-4","reason":"x"}],"asks_apart":[],"words_records":[],"asks_operator_keys":[]}' > "$W/rm-state.json"
printf '#!/bin/sh\ncat "%s/rm-state.json"\n' "$W" > "$W/rmq-probe.sh"
printf '#!/bin/sh\nexit 0\n' > "$W/rmrun-probe.sh"
printf '# chief\n' > "$W/handover/rmchief.md"
printf '# chief\nrelease: R1\n' > "$W/handover/rmchief-rel.md"
tick_py() {
    : > "$FORK_LOG"
    out="$(DOC="$1" TICK_RMQ_PROBE="$W/rmq-probe.sh" TICK_RMRUN_PROBE="$W/rmrun-probe.sh" TICK_RMRUN_LAUNCHER=env PATH="$W/fk:$PATH" bash "$SUT" --doc "$1" 2>/dev/null | sed 's/ reads=[^ ]*//')"
    npy="$("$REAL_GREP" -c '^python3$' "$FORK_LOG")"
}
tick_py "$W/handover/rmchief.md"
py_none="$npy"
tick_py "$W/handover/rmchief-rel.md"
py_rel="$npy"
case "$out" in *' rm-queue=1,'*) pass 'control: the release state reaches the tick line (the queue shows)' ;; *) fail "control: rm-queue (out='$out')" ;; esac
case "$out" in *' rm-blocked=1:ZZZ-1@R-1'*) pass 'control: the blocked ruling shows' ;; *) fail "control: rm-blocked (out='$out')" ;; esac
at_most 'the release state costs the tick one python3 call, not one per field (plus the one that reads the unplaced list)' "$((py_rel - py_none))" 2

dir_writer="$(unset HOME TICK_STATE_DIR; TMPDIR="$W/other"; eval "$(sed -n '/^pool_holds_file() {$/,/^}$/p;/^rf_dir=/p' "$SUT")"; printf '%s' "${rf_dir:-}")"
# shellcheck disable=SC2016
dir_reader="$(unset HOME TICK_STATE_DIR; TMPDIR="$W/other"; eval "$(sed -n 's/^    \(rm_dir="\${TICK_STATE_DIR.*\)$/\1/p' "$SUT")"; printf '%s' "${rm_dir:-}")"
case "$dir_reader" in *'/.himmel/state') pass 'control: the state dir a reader names is found' ;; *) fail "control: reader state dir (got '$dir_reader')" ;; esac
same 'with HOME and TICK_STATE_DIR unset the release state is written where its readers look' "$dir_writer" "$dir_reader"

echo
if [ "$fails" -eq 0 ]; then echo "PASS: all tick fork budget checks"; exit 0; fi
echo "FAILED: $fails"
exit 1
