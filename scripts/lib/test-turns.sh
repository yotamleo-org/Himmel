#!/usr/bin/env bash
# Promise: too much heavy work starts at once on a computer, or work waits for ever on a place whose holder is gone.
set -uo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=prim.sh
. "$LIB/prim.sh"
W="$(tmpdir)" || exit 1
PIDS=""
# shellcheck disable=SC2086 # a list of pids
trap 'kill -9 $PIDS 2>/dev/null; rm -rf "$W"' EXIT
export HIMMEL_TURNS_DIR="$W/turns"
unset HIMMEL_TURN_HELD
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
until_true() {
    local i=0
    while ! "$@" && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    "$@" && echo yes || echo no
}
until_file() { until_true test -e "$1"; }
# shellcheck disable=SC2016 # expanded by the child
hold() { bash "$LIB/turns.sh" "$1" -- bash -c ': > "$1"; while [ -e "$1" ] && [ ! -e "$2" ]; do sleep 0.05; done' _ "$W/$2.up" "$W/$2.stop" 2> "$W/$2.err" & PIDS="$PIDS $!"; LAST=$!; }

hold scan s1
check "the first scan starts" "$(until_file "$W/s1.up")" yes
hold scan s2
second=$LAST
check "a second scan says what it waits for" "$(until_true grep -q "another scan runs on this computer; waiting" "$W/s2.err")" yes
check "a second scan waits" "$([ -e "$W/s2.up" ] && echo ran || echo waits)" waits
sleep 1.5
check "it says so once" "$(grep -c waiting "$W/s2.err")" 1
: > "$W/s1.stop"
check "the second scan starts when the first ends" "$(until_file "$W/s2.up")" yes

hold scan s3
sleep 0.3
kill -9 "$second"
sleep 1.5
check "a scan whose helper was killed keeps its place while it runs" "$([ -e "$W/s3.up" ] && echo ran || echo waits)" waits
: > "$W/s2.stop"
check "and frees it when it ends" "$(until_file "$W/s3.up")" yes
: > "$W/s3.stop"

wait "$LAST"
# shellcheck disable=SC2016 # expanded by the child
bash "$LIB/turns.sh" scan -- bash -c 'bash "$1/turns.sh" scan -- echo inside > "$2"; : > "$2.done"; while [ -e "$2.done" ]; do sleep 0.05; done' _ "$LIB" "$W/inside" 2> "$W/inside.err" & PIDS="$PIDS $!"
outer=$!
check "a scan inside a scan uses its place" "$(until_true test -e "$W/inside.done"; cat "$W/inside")" "yes
inside"
check "without waiting" "$(cat "$W/inside.err")" ""
bash "$LIB/turns.sh" scan -- touch "$W/beside" 2> "$W/beside.err" & PIDS="$PIDS $!"
beside=$!
check "the inner scan leaves the outer one its place" "$(until_true grep -q waiting "$W/beside.err")" yes
rm "$W/inside.done"
wait "$outer" "$beside"

hold scan s4
check "a scan holds the place" "$(until_file "$W/s4.up")" yes
sh -c 'exit 0' & ended=$!
wait "$ended"
HIMMEL_TURN_HELD="scan:$ended" bash "$LIB/turns.sh" scan -- touch "$W/late" 2> "$W/late.err" & PIDS="$PIDS $!"
check "a mark left by a scan that has ended does not count" "$(until_true grep -q waiting "$W/late.err")" yes
kill "$LAST"
check "a scan that is told to end frees its place" "$(until_file "$W/late")" yes

# shellcheck disable=SC2016 # expanded by the child
bash "$LIB/turns.sh" scan -- sh -c 'sleep 60 & echo $! > "$1"' _ "$W/left"
PIDS="$PIDS $(cat "$W/left")"
bash "$LIB/turns.sh" scan -- touch "$W/after" & PIDS="$PIDS $!"
check "what a scan leaves running does not keep the place" "$(until_file "$W/after")" yes
check "the command reads what is piped in" "$(echo piped | bash "$LIB/turns.sh" scan -- cat)" piped

check "the exit code is the command's own" "$(bash "$LIB/turns.sh" scan -- sh -c 'exit 7'; echo $?)" 7
check "a scan runs at the lowest priority" "$(bash "$LIB/turns.sh" scan -- sh -c 'ps -o nice= -p $$' | tr -d ' ')" 19
check "an unknown kind runs nothing" "$(bash "$LIB/turns.sh" lunch -- echo ran 2>/dev/null; echo $?)" 2
mkdir "$W/bin"
printf '#!/bin/sh\nexit 71\n' > "$W/bin/flock"
chmod +x "$W/bin/flock"
check "a lock that cannot be taken at all runs nothing" "$(PATH="$W/bin:$PATH" bash "$LIB/turns.sh" scan -- echo ran 2>/dev/null; echo $?)" 2
: > "$W/file"
check "a folder that cannot be made runs nothing" "$(HIMMEL_TURNS_DIR="$W/file/x" bash "$LIB/turns.sh" scan -- echo ran 2>/dev/null; echo $?)" 2

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed"
exit 1
