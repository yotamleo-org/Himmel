#!/usr/bin/env bash
# Promise: too many test runs work on a shared Mac at once, one that came first waits behind a later one, or a run whose ssh is gone keeps its place.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
W="$(tmpdir)" || exit 1
PIDS=""
# shellcheck disable=SC2086 # a list of pids
trap 'kill $PIDS 2>/dev/null; rm -rf "$W"' EXIT
export HIMMEL_MAC_RUN_DIR="$W/state"
unset HIMMEL_MAC_RUN HIMMEL_MAC_RUN_CALLER
mkdir -p "$W/state"
echo 2 > "$W/state/places"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
until_true() {
    local i=0
    while ! "$@" && [ "$i" -lt 300 ]; do sleep 0.05; i=$((i + 1)); done
    "$@" && echo yes || echo no
}
mr() { python3 -I "$HERE/mac-run.py" "$@"; }
waits() { grep -q "^waits .* $1 " <<< "$(mr --list)"; }
# the folder a run is named after: the first work folder in its path, which is another one when this test itself runs in such a folder
folder() { grep -oE "/(inner_tmp|himmel_tmp)(\.noindex)?/[^/]+" <<< "$1/" | head -n 1 | sed "s#.*/##"; }
gone() { ! kill -0 "$1" 2>/dev/null; }
# shellcheck disable=SC2016 # expanded by the child
hold() { python3 -I "$HERE/mac-run.py" ${SINCE:+--since "$SINCE"} "$1" -- bash -c 'echo $$ > "$1"; while [ ! -e "$2" ]; do sleep 0.05; done' _ "$W/$2.up" "$W/$2.stop" 2> "$W/$2.err" & LAST=$!; PIDS="$PIDS $LAST"; }

hold A a1
check "the first run starts" "$(until_true test -s "$W/a1.up")" yes
hold A a2
check "a second run of the same ticket waits" "$(until_true waits A)" yes
hold B b1
check "another ticket takes the free place, past the one that may not run yet" "$(until_true test -s "$W/b1.up")" yes
b1=$LAST
hold C c1
check "with both places taken the next one waits" "$(until_true waits C)" yes
check "it says what it waits for" "$(until_true grep -q 'C waits for its turn.*2 of 2 places taken' "$W/c1.err")" yes
hold D d1
check "one more waits behind it" "$(until_true waits D)" yes
SINCE=$(($(date +%s) - 600)) hold O o1
check "and one that has waited elsewhere for ten minutes" "$(until_true waits O)" yes
: > "$W/b1.stop"
check "the one that has waited longest gets the free place" "$(until_true test -s "$W/o1.up")" yes
: > "$W/o1.stop"
check "then the one that came first" "$(until_true test -s "$W/c1.up")" yes
wait "$b1"
check "and the later one still waits" "$([ -e "$W/d1.up" ] && echo started || echo waits)" waits
: > "$W/a1.stop"
check "a freed ticket takes its turn in the order it came" "$(until_true test -s "$W/a2.up")" yes
: > "$W/a2.stop"; : > "$W/c1.stop"
check "then the last one" "$(until_true test -s "$W/d1.up")" yes
: > "$W/d1.stop"
wait "$LAST"

sleep 300 & boss=$!
# shellcheck disable=SC2016 # expanded by the child
HIMMEL_MAC_RUN_CALLER=$boss python3 -I "$HERE/mac-run.py" E -- bash -c 'sleep 300 & echo $! > "$1.part" && mv "$1.part" "$1"; wait' _ "$W/e.child" 2> "$W/e.err" & run=$!
PIDS="$PIDS $run"
check "a run over ssh starts" "$(until_true test -s "$W/e.child")" yes
kill "$boss"
wait "$run"
check "when its ssh is gone it ends with 143" "$?" 143
check "and so does what it started" "$(until_true gone "$(cat "$W/e.child")")" yes
check "its place is free" "$(mr --list | wc -l | tr -d ' ')" 0

hold F f1
check "a run is there" "$(until_true test -s "$W/f1.up")" yes
kill -9 "$LAST"
wait "$LAST" 2>/dev/null
check "a killed holder frees its place" "$(mr --list | wc -l | tr -d ' ')" 0
: > "$W/f1.stop"

mr G -- bash -c 'exit 7'
check "the exit code is the command's own" "$?" 7
check "a run inside a run needs no second place" "$(mr G -- python3 -I "$HERE/mac-run.py" G -- echo inside)" inside
mr G 2>/dev/null
check "a wrong call runs nothing" "$?" 2
check "each run is measured" "$(grep -c '"waited_s": [0-9]*, "ran_s": [0-9]*, "rc": ' "$W/state/runs.jsonl")" 9

load() { python3 -I -c '
import os, runpy, sys
load = float(sys.argv[2])
os.getloadavg, os.cpu_count = (lambda: (1.0, load, 1.0)), (lambda: 12)
sys.argv = [sys.argv[1], "--load"]
runpy.run_path(sys.argv[0], run_name="__main__")' "$HERE/mac-run.py" "$1"; }
check "twice the processors gives no line" "$(load 24)" ""
# what ps and lsof add: a busy and an idle folder outside the line, and one that belongs to the run with a place
mkdir -p "$W/bin"
cat > "$W/bin/ps" <<'SH'
#!/bin/sh
PATH=/bin:/usr/bin ps "$@"
case "$*" in *pcpu*) echo "990001 1 150.0 /bin/git"; echo "990002 1 3.0 /bin/sleep"; echo "990003 $(cat "$IN_PID") 80.0 /bin/bun" ;; esac
SH
cat > "$W/bin/lsof" <<'SH'
#!/bin/sh
printf 'p990001\nn/Users/x/inner_tmp/OUT-1/repo\np990002\nn/Volumes/S/himmel_tmp/IDLE-1\np990003\nn/Users/x/inner_tmp.noindex/IN-1/a\n'
[ ! -e "$MORE" ] || printf 'p990001\nn/Users/x/inner_tmp/OUT-2\n'
SH
chmod +x "$W/bin/ps" "$W/bin/lsof"
export IN_PID="$W/h1.up" MORE="$W/more"
hold H h1
check "a run has a place" "$(until_true test -s "$W/h1.up")" yes
seen() { PATH="$W/bin:$PATH" load 62; }
check "more than that names the folders outside the line first, the run with a place apart, and no idle one" "$(seen | sed 's/ Turns.*//')" \
    "The Mac is overloaded: load 62 on 12 processors over five minutes. Outside the waiting line: OUT-1 (150 % of a processor, 1 processes). In it: IN-1 (80 % of a processor, 1 processes)."
check "the same again gives no line" "$(seen)" ""
: > "$MORE"
check "a new folder outside gives one" "$(seen | grep -c 'Outside the waiting line: .*OUT-2')" 1
check "and only one" "$(seen)" ""
touch -t 202001010000 "$W/state/alerted"
check "after half an hour it says it again" "$(seen | grep -c 'load 62')" 1
: > "$W/h1.stop"
wait "$LAST"

if command -v zsh >/dev/null && [ -x /usr/bin/python3 ]; then
    mkdir -p "$W/z" "$W/inner_tmp/TICKET-2"
    mr --shell-line > "$W/z/.zshenv"
    # shellcheck disable=SC2016 # the script itself
    echo 'echo "$HIMMEL_MAC_RUN"' > "$W/inner_tmp/TICKET-2/prove.sh"
    over_ssh() { ZDOTDIR="$W/z" SSH_CONNECTION=x zsh -c "$1"; }
    check "a test run over ssh takes its turn by itself, under its folder's name" "$(over_ssh "bash $W/inner_tmp/TICKET-2/prove.sh")" "$(folder "$W/inner_tmp/TICKET-2")"
    ln -s "$HERE/mac-run.py" "$W/mac-run"
    echo 1 > "$W/state/places"
    check "a run that names its ticket keeps that name and needs one place" "$(over_ssh "python3 -I $W/mac-run TICKET-3 -- bash $W/inner_tmp/TICKET-2/prove.sh; grep -o 'TICKET-3\", \"waited' $W/state/runs.jsonl; python3 -I $W/mac-run --list | grep -c 'runs .* TICKET-3 '")" "TICKET-3
1"
    check "reading a log does not" "$(over_ssh "echo \"\$HIMMEL_MAC_RUN\"; cat $W/inner_tmp/TICKET-2/prove.sh")" "
$(cat "$W/inner_tmp/TICKET-2/prove.sh")"
    check "nor does a shell that did not come over ssh" "$(ZDOTDIR="$W/z" SSH_CONNECTION="" zsh -c "bash $W/inner_tmp/TICKET-2/prove.sh")" ""
fi

[ "$fails" -eq 0 ] && echo "all passed"
[ "$fails" -eq 0 ]
