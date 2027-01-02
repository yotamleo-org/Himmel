#!/usr/bin/env bash
# Promise: too many test runs work on a shared Mac at once, one that came first waits behind a later one, or a run whose ssh is gone keeps its place.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
W="$(tmpdir)" || exit 1
# shellcheck disable=SC2046 # a list of pids
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$W"' EXIT
export HIMMEL_MAC_RUN_DIR="$W/state"
unset HIMMEL_MAC_RUN HIMMEL_MAC_RUN_CALLER
export HIMMEL_MAC_RUN_STEP_S=0.1 HIMMEL_MAC_RUN_FEW=1
mkdir -p "$W/state" "$W/sys"
cat > "$W/sys/top" <<'SH'
#!/bin/sh
echo "CPU usage: 1.0% user, 0.0% sys, 99.0% idle"
look() { echo "CPU usage: 44.0% user, $(cat "$ROOM/system")% sys, $(cat "$ROOM/idle")% idle" && echo >> "$ROOM/looks.$$"; }
look
[ "$2" = 0 ] || { printf 'PID    MEM\n990004 9G\n'; look; printf 'PID    MEM\n990004 6117M+\n990005 4813M\n990006 1024M-\n990007 512M\n990008 512M\n990010 512M\n'; exit 0; }
while look; do sleep 0.1; done
SH
cat > "$W/sys/sysctl" <<'SH'
#!/bin/sh
cat "$ROOM/memory"
SH
cat > "$W/sys/taskpolicy" <<'SH'
#!/bin/sh
[ "$1 $2" = "-c utility" ] || exit 64
shift 2
RUN_CLASS=utility exec "$@"
SH
chmod +x "$W/sys/top" "$W/sys/sysctl" "$W/sys/taskpolicy"
export ROOM="$W" PATH="$W/sys:$PATH"
idle() { echo "$1" > "$W/idle.new" && mv "$W/idle.new" "$W/idle"; }
idle 90
echo 10.0 > "$W/system"
echo 1 > "$W/memory"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
until_true() {
    local i=0
    while ! "$@" && [ "$i" -lt 300 ]; do sleep 0.05; i=$((i + 1)); done
    "$@" && echo yes || echo no
}
mr() { python3 -I "$HERE/mac-run.py" "$@"; }
waits() { grep -q "^waits .* $1 " <<< "$(mr --list)"; }
folder() { grep -oE "/(inner_tmp|himmel_tmp)(\.noindex)?/[^/]+" <<< "$1/" | head -n 1 | sed "s#.*/##"; }
gone() { ! kill -0 "$1" 2>/dev/null; }
# shellcheck disable=SC2016 # expanded by the child
hold() { python3 -I "$HERE/mac-run.py" ${SINCE:+--since "$SINCE"} "$1" -- bash -c 'echo $$ > "$1"; while [ -e "$1" ] && [ ! -e "$2" ]; do sleep 0.05; done' _ "$W/$2.up" "$W/$2.stop" 2> "$W/$2.err" & LAST=$!; }

hold A a1
check "the first run starts" "$(until_true test -s "$W/a1.up")" yes
hold A a2
check "a second run of the same ticket waits" "$(until_true waits A)" yes
hold B b1
check "another ticket starts while the Mac has room, past the one that may not run yet" "$(until_true test -s "$W/b1.up")" yes
b1=$LAST
idle 0.5
hold C c1
check "with no processor free the next one waits" "$(until_true waits C)" yes
check "it says what it waits for" "$(until_true grep -q 'C waits for its turn.*2 at work (A, B), 2 waiting' "$W/c1.err")" yes
hold D d1
check "one more waits behind it" "$(until_true waits D)" yes
SINCE=$(($(date +%s) - 600)) hold O o1
check "and one that has waited elsewhere for ten minutes" "$(until_true waits O)" yes
: > "$W/b1.stop"
wait "$b1"
sleep 2
check "a run that ends makes no room by itself while the processors are busy" "$(mr --list | grep -c '^runs')" 1
: > "$W/a1.stop"
check "with nothing at work one may always go: the one that has waited longest" "$(until_true test -s "$W/o1.up")" yes
sleep 2
check "and only that one" "$(mr --list | grep -c '^runs')" 1
echo 2 > "$W/memory"
idle 90
sleep 2
check "processors alone are not enough while memory is short" "$(mr --list | grep -c '^runs')" 1
echo 50.0 > "$W/system"
rm "$W"/looks.*
seen_by_all() { for f in "$W"/looks.*; do [ "$(cat "$f" 2>/dev/null | wc -l)" -ge 14 ] || return 1; done; }
check "the new numbers have been read by every waiting run" "$(until_true seen_by_all)" yes
echo 1 > "$W/memory"
sleep 2
check "nor while the system itself takes more than a third of the processors" "$(mr --list | grep -c '^runs')" 1
echo 10.0 > "$W/system"
check "with room again all start" "$(until_true test -s "$W/a2.up" -a -s "$W/c1.up" -a -s "$W/d1.up")" yes
check "in the order they came" "$(cd "$W" && find a2.up -newer c1.up; cd "$W" && find c1.up -newer d1.up)" ""
: > "$W/o1.stop"; : > "$W/a2.stop"; : > "$W/c1.stop"; : > "$W/d1.stop"
wait "$LAST"
empty() { [ -z "$(mr --list)" ]; }
check "the line is empty again" "$(until_true empty)" yes

idle 0.5
echo 50.0 > "$W/system"
HIMMEL_MAC_RUN_FEW=2
hold K k1
check "a run starts on a Mac whose processors are all busy" "$(until_true test -s "$W/k1.up")" yes
mkdir "$W/checking"
printf '#!/bin/sh\nPATH=/bin:/usr/bin ps "$@" | grep -v shellcheck\ncase "$*" in *pcpu*) cat "%s" ;; esac\n' "$W/checks" > "$W/checking/ps"
chmod +x "$W/checking/ps"
echo "990009 1 90.0 /opt/homebrew/bin/shellcheck" > "$W/checks"
PATH="$W/checking:$PATH" hold L l1
sleep 2
check "the short checks outside the line count as one of the few" "$([ -e "$W/l1.up" ] && echo started || echo waits)" waits
echo "990009 $(cat "$W/k1.up") 90.0 /opt/homebrew/bin/shellcheck" > "$W/checks"
check "one that a run in the line started is not counted again, so the next run starts" "$(until_true test -s "$W/l1.up")" yes
hold N n1
sleep 2
check "but no more than that" "$([ -e "$W/n1.up" ] && echo started || echo waits)" waits
: > "$W/k1.stop"; : > "$W/l1.stop"; : > "$W/n1.stop"
wait "$LAST"
check "these have ended" "$(until_true empty)" yes
HIMMEL_MAC_RUN_FEW=1
echo 10.0 > "$W/system"
idle 90

HIMMEL_MAC_RUN_STEP_S=600
hold S s1
check "a run starts" "$(until_true test -s "$W/s1.up")" yes
hold T t1
sleep 2
check "right after a start the next one waits until that start shows in the numbers" "$([ -e "$W/t1.up" ] && echo started || echo waits)" waits
: > "$W/s1.stop"
check "but not once nothing is at work" "$(until_true test -s "$W/t1.up")" yes
: > "$W/t1.stop"
wait "$LAST"
HIMMEL_MAC_RUN_STEP_S=0.1
check "no helper of a waiting run is left" "$(pgrep -f "$W/sys/top" | wc -l | tr -d ' ')" 0
# shellcheck disable=SC2016 # expanded by the child
check "a run works in the class that lets a person's programs go first" "$(mr U -- sh -c 'echo "$RUN_CLASS"')" utility

sleep 300 & boss=$!
# shellcheck disable=SC2016 # expanded by the child
HIMMEL_MAC_RUN_CALLER=$boss python3 -I "$HERE/mac-run.py" E -- bash -c 'sleep 300 & echo $! > "$1.part" && mv "$1.part" "$1"; wait' _ "$W/e.child" 2> "$W/e.err" & run=$!
check "a run over ssh starts" "$(until_true test -s "$W/e.child")" yes
kill "$boss"
wait "$run"
check "when its ssh is gone it ends with 143" "$?" 143
check "and so does what it started" "$(until_true gone "$(cat "$W/e.child")")" yes
check "its place is free" "$(mr --list | wc -l | tr -d ' ')" 0

sleep 300 & boss=$!
cat > "$W/detach.py" <<'PY'
import subprocess, sys, time
p = subprocess.Popen(["sleep", "300"], start_new_session=True)
time.sleep(3)
open(sys.argv[1], "w").write(str(p.pid))
PY
# shellcheck disable=SC2016 # expanded by the child
HIMMEL_MAC_RUN_CALLER=$boss python3 -I "$HERE/mac-run.py" E -- bash -c 'python3 -I "$1" "$2"; touch "$2.on"; sleep 300' _ "$W/detach.py" "$W/e2.child" 2>/dev/null & run=$!
check "a program has detached itself and its parent is gone" "$(until_true test -e "$W/e2.child.on")" yes
kill "$boss"
wait "$run"
check "it ends with the run as well" "$(until_true gone "$(cat "$W/e2.child")")" yes
# shellcheck disable=SC2016 # expanded by the child
mr E -- bash -c 'bash -c '\''trap "sleep 300 & echo \$! > $1; exit" TERM; touch $1.on; while :; do sleep 0.1; done'\'' _ "$1" & while [ ! -e "$1.on" ]; do sleep 0.1; done' _ "$W/e3.child"
check "what a program starts while it is being ended goes too" "$(until_true gone "$(cat "$W/e3.child" || echo $$)")" yes

hold F f1
check "a run is there" "$(until_true test -s "$W/f1.up")" yes
check "the list shows its command" "$(mr --list | grep -c '^runs .* F  bash -c echo')" 1
check "but no file keeps it" "$(cat "$W"/state/line/* | grep -c 'bash')" 0
kill -9 "$LAST"
wait "$LAST" 2>/dev/null
check "a killed holder frees its place" "$(mr --list | wc -l | tr -d ' ')" 0
: > "$W/f1.stop"

mr G -- bash -c 'exit 7'
check "the exit code is the command's own" "$?" 7
check "a run inside a run needs no second place" "$(mr G -- python3 -I "$HERE/mac-run.py" G -- echo inside)" inside
mr G 2>/dev/null
check "a wrong call runs nothing" "$?" 2
check "each run is measured" "$(grep -c '"waited_s": [0-9]*, "ran_s": [0-9]*, "rc": ' "$W/state/runs.jsonl")" 17

cat > "$W/stopped.py" <<'PY'
import os, runpy, signal, subprocess, sys
child, run = sys.argv[1:]
start = subprocess.Popen.__init__
def stopped(self, argv, *a, **k):
    start(self, argv, *a, **k)
    if "sleep" in argv:
        open(child, "w").write(str(self.pid))
        os.kill(os.getpid(), signal.SIGTERM)
subprocess.Popen.__init__ = stopped
sys.argv = [run, "P", "--", "sleep", "300"]
runpy.run_path(run, run_name="__main__")
PY
python3 -I "$W/stopped.py" "$W/p.child" "$HERE/mac-run.py" 2>/dev/null
check "a run that is stopped in the moment its program starts ends with 143" "$?" 143
check "and the program is not left behind" "$(until_true gone "$(cat "$W/p.child")")" yes

mkdir "$W/above"
# shellcheck disable=SC2016 # the script itself
printf '#!/bin/sh\ncase "$*" in *pcpu*) echo "$PPID 990011 0.0 python3"; cat "$ROOM/above/rows" ;; *) PATH=/bin:/usr/bin exec ps "$@" ;; esac\n' > "$W/above/ps"
chmod +x "$W/above/ps"
below_this() { printf '%s\n' "$@" "1 0 0.0 launchd" > "$W/above/rows"; PATH="$W/above:$PATH" SSH_CONNECTION=x python3 -I "$HERE/mac-run.py" Q -- echo started 2>&1; }
check "a run whose ssh is gone before the first look does not start" "$(below_this "990011 1 0.0 zsh")" "mac-run: Q ended: the ssh connection is gone"
check "one in a window that outlives its ssh does" "$(below_this "990011 990012 0.0 -zsh" "990012 1 0.0 tmux")" started

load() { python3 -I -c '
import os, runpy, sys
os.cpu_count = lambda: 12
sys.argv = [sys.argv[1], "--load"]
runpy.run_path(sys.argv[0], run_name="__main__")' "$HERE/mac-run.py"; }
mkdir -p "$W/bin"
cat > "$W/bin/ps" <<'SH'
#!/bin/sh
PATH=/bin:/usr/bin ps "$@"
case "$*" in *pcpu*) echo "990001 1 ${OUT_IDLE:-150}.0 /bin/git"; echo "990002 1 3.0 /bin/sleep"; echo "990003 $(cat "$IN_PID") 80.0 /bin/bun" ;;
*comm=*990004*) printf '990004 /S/VirtualMachine\n990005 /b c/shellcheck\n990006 node\n990007 /A/T3 Code\n990008 python3\n990010 python3\n' ;;
*args=*990004*) printf '990004 /S/VirtualMachine\n990005 /b c/shellcheck --format=json -- lib/a.sh lib/b.sh\n990006 node x/y.js\n990007 /A/T3 Code --type=gpu\n990008 python3 -I /x/tool.py\n990010 python3 install.py\n' ;; esac
SH
cat > "$W/bin/lsof" <<'SH'
#!/bin/sh
[ "$1" != -p ] || { printf 'p990004\nn/V/caches/tart/vms/guest-1/disk.img\np990005\nn/Users/x/.himmel-shellcheck.1/tree\np990006\nn/Users/x/inner_tmp/MEM-1\n'; exit; }
printf 'p990001\nn/Users/x/inner_tmp/OUT-1/repo\np990002\nn/Volumes/S/himmel_tmp/IDLE-1\np990003\nn/Users/x/inner_tmp.noindex/IN-1/a\n'
SH
chmod +x "$W/bin/ps" "$W/bin/lsof"
idle 0.5
echo 50.0 > "$W/system"
export IN_PID="$W/h1.up"
hold H h1
check "a run has a place" "$(until_true test -s "$W/h1.up")" yes
seen() { PATH="$W/bin:$PATH" load; }
ten_minutes_idle_and_outside() { python3 -I -c 'import json, sys, time
json.dump([[time.time() - 60 * i, float(sys.argv[1]), float(sys.argv[2])] for i in range(10, 0, -1)], open(sys.argv[3], "w"))' "$1" "$2" "$W/state/looks"; }
OUT_IDLE=30
export OUT_IDLE
check "a first look gives no line" "$(seen)" ""
SINCE=$(($(date +%s) - 965)) hold I i1
check "one waits long" "$(until_true waits I)" yes
i1=$LAST
ten_minutes_idle_and_outside 27 30
check "a busy Mac with processors free is not overloaded, at any load and any wait" "$(seen)" ""
ten_minutes_idle_and_outside 0.5 30
check "no free processor for ten minutes while one waits long is" "$(seen | sed 's/ Turns.*//')" \
    "The Mac is overloaded: no processor was free for ten minutes and a run has waited 16 minutes for its turn. Right now 44 % of the processors work for programs, 50 % for the system (starting and ending programs, files), 0 % do nothing. Most memory: VirtualMachine 6.0 GB (guest-1), shellcheck 4.7 GB (lib/a.sh), node 1.0 GB (MEM-1), T3 Code 0.5 GB (process 990007), python3 0.5 GB (/x/tool.py), python3 0.5 GB (install.py). Outside the waiting line: OUT-1 (30 % of a processor, 1 processes). In it: IN-1 (80 % of a processor, 1 processes)."
check "the same again gives no line" "$(seen)" ""
mr --load-unsaid
check "unless the chief did not get it" "$(seen | grep -c 'has waited')" 1
echo 2 > "$W/memory"
check "a second reason is said too, without the first" "$(seen | grep -c 'overloaded: memory is short. Right now')" 1
mr --load-unsaid
check "and alone again when the chief did not get it" "$(seen | grep -c 'overloaded: memory is short. Right now')" 1
echo 1 > "$W/memory"
ten_minutes_idle_and_outside 27 30
check "calm again" "$(seen)" ""
echo 2 > "$W/memory"
check "memory that is short again within the hour gives no second line" "$(seen)" ""
echo 1 > "$W/memory"
: > "$W/i1.stop"
kill "$i1"
wait "$i1" 2>/dev/null
rm "$W/state/said"
SINCE=$(($(date +%s) - 965)) hold H h2
check "a run that waits for its own ticket is there" "$(until_true waits H)" yes
ten_minutes_idle_and_outside 0.5 30
check "no free processor while nobody else waits gives no line" "$(seen)" ""
OUT_IDLE=150
ten_minutes_idle_and_outside 27 150
check "much work outside the line gives one, and names the folder" "$(seen | grep -c 'overloaded: work outside the waiting line took 1 of 12 processors for ten minutes. .*Outside the waiting line: OUT-1 (150 %')" 1
: > "$W/h2.stop"
: > "$W/h1.stop"
wait "$LAST"

if command -v zsh >/dev/null && [ -x /usr/bin/python3 ]; then
    mkdir -p "$W/z" "$W/inner_tmp/TICKET-2"
    mr --shell-line > "$W/z/.zshenv"
    # shellcheck disable=SC2016 # the script itself
    echo 'echo "$HIMMEL_MAC_RUN"' > "$W/inner_tmp/TICKET-2/prove.sh"
    over_ssh() { HIMMEL_MAC_RUN_CALLER=$$ ZDOTDIR="$W/z" SSH_CONNECTION=x zsh -c "$1"; }
    check "a test run over ssh takes its turn by itself, under its folder's name" "$(over_ssh "bash $W/inner_tmp/TICKET-2/prove.sh")" "$(folder "$W/inner_tmp/TICKET-2")"
    chmod +x "$W/inner_tmp/TICKET-2/prove.sh"
    check "so does a test that is started without bash" "$(over_ssh "cd / && $W/inner_tmp/TICKET-2/prove.sh")" "$(folder "$W/inner_tmp/TICKET-2")"
    for form in "X=1 P" "env X=1 P" "timeout 600 P" "cd /
P" "P|cat" "P&&true"; do
        check "and this form of it: $form" "$(over_ssh "timeout() { shift; \"\$@\"; }; ${form//P/$W/inner_tmp/TICKET-2/prove.sh}")" "$(folder "$W/inner_tmp/TICKET-2")"
    done
    mkdir "$W/inner_tmp/TICKET-2/bin"
    for tool in pytest vitest bunx cargo python3; do cp "$W/inner_tmp/TICKET-2/prove.sh" "$W/inner_tmp/TICKET-2/bin/$tool"; done
    for form in "pytest -q" "cargo test" "python3 -m pytest" "bunx vitest run" "$W/inner_tmp/TICKET-2/bin/vitest run"; do
        check "and $form" "$(over_ssh "PATH=$W/inner_tmp/TICKET-2/bin:\$PATH; $form")" "$(folder "$W/inner_tmp/TICKET-2")"
    done
    cp "$W/inner_tmp/TICKET-2/prove.sh" "$W/inner_tmp/TICKET-2/test-restart.sh"
    check "and one with 'start' in its name" "$(over_ssh "bash $W/inner_tmp/TICKET-2/test-restart.sh")" "$(folder "$W/inner_tmp/TICKET-2")"
    ln -s "$HERE/mac-run.py" "$W/mac-run"
    idle 0
    check "a run that names its ticket keeps that name and does not wait for itself" "$(over_ssh "python3 -I $W/mac-run TICKET-3 -- bash $W/inner_tmp/TICKET-2/prove.sh; grep -o 'TICKET-3\", \"waited' $W/state/runs.jsonl; python3 -I $W/mac-run --list | grep -c 'runs .* TICKET-3 '")" "TICKET-3
1"
    check "nor does one that says since when it waited" "$(over_ssh "python3 -I $W/mac-run --since $(($(date +%s) - 500)) TICKET-4 -- bash $W/inner_tmp/TICKET-2/prove.sh")" TICKET-4
    check "and that time counts" "$(grep -cE 'TICKET-4", "waited_s": 50[0-9]' "$W/state/runs.jsonl")" 1
    check "reading a log does not" "$(over_ssh "echo \"\$HIMMEL_MAC_RUN\"; cat $W/inner_tmp/TICKET-2/prove.sh")" "
$(cat "$W/inner_tmp/TICKET-2/prove.sh")"
    mkdir "$W/run.cOTMsh" && cp "$W/inner_tmp/TICKET-2/prove.sh" "$W/run.cOTMsh/"
    check "nor does reading one in a folder whose name ends like a shell" "$(over_ssh "echo \"\$HIMMEL_MAC_RUN\"; cat $W/run.cOTMsh/prove.sh")" "
$(cat "$W/inner_tmp/TICKET-2/prove.sh")"
    check "nor does a search in a test" "$(over_ssh "echo \"\$HIMMEL_MAC_RUN\"; env X=1 grep -c echo $W/inner_tmp/TICKET-2/prove.sh")" "
1"
    check "nor does reading a test after a setting" "$(over_ssh "echo \"\$HIMMEL_MAC_RUN\"; n=0;cat $W/inner_tmp/TICKET-2/prove.sh")" "
$(cat "$W/inner_tmp/TICKET-2/prove.sh")"
    check "nor does a shell that did not come over ssh" "$(ZDOTDIR="$W/z" SSH_CONNECTION="" zsh -c "bash $W/inner_tmp/TICKET-2/prove.sh")" ""
fi

[ "$fails" -eq 0 ] && echo "all passed"
[ "$fails" -eq 0 ]
