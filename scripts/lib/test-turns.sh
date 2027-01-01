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
until_file() {
    local i=0
    while [ ! -e "$1" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    [ -e "$1" ] && echo yes || echo no
}
# shellcheck disable=SC2016 # expanded by the child
hold() { bash "$LIB/turns.sh" "$1" -- bash -c ': > "$1"; while [ ! -e "$2" ]; do sleep 0.05; done' _ "$W/$2.up" "$W/$2.stop" 2> "$W/$2.err" & PIDS="$PIDS $!"; LAST=$!; }

hold scan s1
check "the first scan starts" "$(until_file "$W/s1.up")" yes
hold scan s2
second=$LAST
sleep 1.5
check "a second scan waits" "$([ -e "$W/s2.up" ] && echo ran || echo waits)" waits
check "it says once what it waits for" "$(grep -c 'all 1 places for scan work on this computer are taken; waiting' "$W/s2.err")" 1
hold api a1
check "an API run does not wait for a scan" "$(until_file "$W/a1.up")" yes
: > "$W/s1.stop"
check "the second scan starts when the first ends" "$(until_file "$W/s2.up")" yes

hold scan s3
sleep 0.3
kill -9 "$second"
check "a killed holder frees its place" "$(until_file "$W/s3.up")" yes
: > "$W/s3.stop"

for n in 2 3 4 5; do hold api "a$n"; done
for n in 2 3 4 5; do check "API run $n starts" "$(until_file "$W/a$n.up")" yes; done
hold api a6
sleep 1.5
check "a sixth API run waits" "$([ -e "$W/a6.up" ] && echo ran || echo waits)" waits
: > "$W/a4.stop"
check "it starts when one of the five ends" "$(until_file "$W/a6.up")" yes
check "a run inside a run needs no second place" "$(HIMMEL_TURN_HELD=api bash "$LIB/turns.sh" api -- echo inside)" inside

check "the exit code is the command's own" "$(bash "$LIB/turns.sh" scan -- sh -c 'exit 7'; echo $?)" 7
check "a scan runs at the lowest priority" "$(bash "$LIB/turns.sh" scan -- sh -c 'ps -o nice= -p $$' | tr -d ' ')" 19
check "an unknown kind runs nothing" "$(bash "$LIB/turns.sh" lunch -- echo ran 2>/dev/null; echo $?)" 2
: > "$W/file"
check "a folder that cannot be made runs nothing" "$(HIMMEL_TURNS_DIR="$W/file/x" bash "$LIB/turns.sh" scan -- echo ran 2>/dev/null; echo $?)" 2

for n in 1 2 3 5 6; do : > "$W/a$n.stop"; done
[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed"
exit 1
