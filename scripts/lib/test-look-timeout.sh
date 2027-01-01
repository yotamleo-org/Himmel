#!/usr/bin/env bash
# test-look-timeout.sh — a working command goes on past its limit, a hung one is reported and stopped.
# Promise: a command that still works is not cut off at its limit, and one that hangs or was stopped is never called passed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=prim.sh
. "$HERE/prim.sh" || exit 1
t=$(tmpdir) || exit 1
trap 'rm -rf "$t"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got [$2] want [$3]"; fails=$((fails + 1)); fi
}
says() {
    if grep -Eq "$2" "$t/$3.look"; then echo "ok - $1"; else echo "FAIL - $1: $(cat "$t/$3.look")"; fails=$((fails + 1)); fi
}
look() {
    local id=$1 limit=$2 most=$3
    shift 3
    exec > "$t/$id.log" 2>&1
    bash "$HERE/look-timeout.sh" --name "$id" --log "$t/$id.log" --report "$t/$id.look" --limit "$limit" --most "$most" --grace 1 -- "$@"
    printf '%s\n' "$?" > "$t/$id.code"
}
cat > "$t/slow.sh" <<'SHEOF'
while [ "$SECONDS" -lt 8 ]; do echo row; sleep 0.3; done
exit 7
SHEOF
printf 'echo row\nsleep 60\n' > "$t/hung.sh"
printf 'while :; do :; done\n' > "$t/spin.sh"
printf 'sleep 3; echo row; sleep 60\n' > "$t/idle.sh"
printf 'while :; do echo row; sleep 0.3; done\n' > "$t/endless.sh"
cat > "$t/deaf.sh" <<'SHEOF'
trap '' TERM
echo $$ > "$1"
while :; do sleep 1; done
SHEOF
cat > "$t/asks.sh" <<'SHEOF'
trap 'cp "$1" "$2"; : > "$1"; exit 0' TERM
while :; do sleep 0.2; done
SHEOF
cat > "$t/killed.sh" <<'SHEOF'
kill -KILL $$
SHEOF
cat > "$t/outside.sh" <<'SHEOF'
trap '' TERM
echo $$ > "$1"
while :; do sleep 1; done
SHEOF
cat > "$t/parent.sh" <<'SHEOF'
echo $$ > "$2"
bash "$1" "$3" &
wait
SHEOF
cat > "$t/starved.sh" <<'SHEOF'
sleep 3; echo row
while [ "$SECONDS" -lt 12 ]; do :; done
exit 7
SHEOF
mkdir "$t/bin" "$t/busy" || exit 1
cat > "$t/busy/ps" <<'SHEOF'
#!/usr/bin/env bash
case "$*" in *time=*) "$REAL_PS" "$@" | awk '{ $5 = "00:00:00"; print }' ;; *) exec "$REAL_PS" "$@" ;; esac
SHEOF
cat > "$t/bin/ps" <<'SHEOF'
#!/usr/bin/env bash
if [ -s "$LEAD" ] && ! kill -0 "$(cat "$LEAD")" 2>/dev/null && mkdir "$LEAD.once" 2>/dev/null; then exit 143; fi
exec "$REAL_PS" "$@"
SHEOF
chmod +x "$t/bin/ps" "$t/busy/ps" || exit 1

alive() { case "$(ps -o stat= -p "$(cat "$1")")" in ''|Z*) echo no ;; *) echo yes ;; esac; }
look slow 3 60 bash "$t/slow.sh" &
look hung 08 60 bash "$t/hung.sh" &
look spin 3 60 bash "$t/spin.sh" &
REAL_PS=$(command -v ps) PATH="$t/busy:$PATH" look starved 10 60 bash "$t/starved.sh" &
REAL_PS=$(command -v ps) PATH="$t/busy:$PATH" look idle 10 60 bash "$t/idle.sh" &
look endless 3 6 bash "$t/endless.sh" &
look deaf 3 60 bash "$t/deaf.sh" "$t/deaf.pid" &
REAL_PS=$(command -v ps) LEAD=$t/lead.pid PATH="$t/bin:$PATH" look orphan 3 60 bash "$t/parent.sh" "$t/deaf.sh" "$t/lead.pid" "$t/orphan.pid" &
look asks 3 60 bash "$t/asks.sh" "$t/asks.look" "$t/seen" &
look killed 20 60 bash "$t/killed.sh" &
printf 'typed\n' | look input 20 60 cat &
bash "$HERE/look-timeout.sh" --name term --log "$t/none" --report "$t/term.look" --limit 40 --most 60 --grace 1 -- \
    bash "$t/outside.sh" "$t/term.pid" &
term=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ ! -s "$t/term.pid" ] || break; sleep 0.5; done
check "the command of the next rows runs" "$(alive "$t/term.pid")" yes
kill -TERM "$term"
wait "$term"
check "a stop from outside is passed on" "$?" 143
wait
check "and the command is gone" "$(alive "$t/term.pid")" no
check "a command that writes past its limit ends by itself, with its own code" "$(cat "$t/slow.code")" 7
says "and a line says so" '^\[LOOK\] slow after .*still working, not stopped$' slow
check "a silent command is stopped" "$(cat "$t/hung.code")" 124
says "and reported first" '^\[LOOK\] hung after .*no sign of progress, stopping it\. Its processes:$' hung
says "with its processes" '^ +[0-9]+ S.*sleep$' hung
check "a command that computes without a line is stopped" "$(cat "$t/spin.code")" 124
check "a command that wants to compute after a line, but gets less than a second of processor time, goes on" "$(cat "$t/starved.code")" 7
says "and a line says so" '^\[LOOK\] starved after .*processor 0s \(0 new\).*still working, not stopped$' starved
check "one that only sleeps after a line is stopped" "$(cat "$t/idle.code")" 124
says "at its limit" '^\[LOOK\] idle after 1[0-4]s .*no sign of progress, stopping it' idle
check "a command that writes without end is stopped" "$(cat "$t/endless.code")" 124
says "at the most it may take" '^\[LOOK\] endless after [67]s .*the run has no time left, stopping it' endless
check "a command that ignores TERM is stopped" "$(cat "$t/deaf.code")" 124
check "and is gone" "$(alive "$t/deaf.pid")" no
check "a command whose child ignores TERM is stopped" "$(cat "$t/orphan.code")" 124
check "after it had begun to ignore TERM" "$([ -s "$t/orphan.pid" ] && echo yes)" yes
check "while ps itself was stopped once" "$([ -d "$t/lead.pid.once" ] && echo yes)" yes
check "and the child is gone" "$(alive "$t/orphan.pid")" no
if [ "$(alive "$t/orphan.pid")" = yes ]; then kill -KILL "$(cat "$t/orphan.pid")"; fi
check "what was seen is written before the stop reaches the command" "$(grep -c 'no sign of progress, stopping it' "$t/seen")" 1
check "a command that ends with 0 on the stop still counts as stopped" "$(cat "$t/asks.code")" 124
check "a killed command gives its own code" "$(cat "$t/killed.code")" 137
check "the input reaches the command" "$(cat "$t/input.log")" typed
bash "$HERE/look-timeout.sh" --name x --log "$t/a" --report "$t/a" --limit 1 --most 1 --grace 0 -- true 2>/dev/null
check "one file for log and report is refused" "$?" 2
[ "$fails" -eq 0 ] || { echo "FAIL: $fails"; exit 1; }
echo "all passed"
