#!/usr/bin/env bash
# Promise: a later tick reports each failed detached `jira release rm-run` once
# (split from test-tick-rmqueue.sh, which covers when the run is launched). The state read and the rm-run are
# stubbed; nothing touches Jira.
# shellcheck disable=SC2015,SC2016  # `[ cond ] && pass || fail`: pass() cannot fail; single-quoted stub bodies expand at run time
KP=HIMMEL
set -uo pipefail

if [ "$(uname -s)" = Darwin ]; then
  echo "SKIP - tick.sh is Linux-only by design (tick.sh:11-12); $KP-7641"
  exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/tick.sh"
W="$(mktemp -d -t tick-rmrun-seen-test.XXXXXX)" || exit 1
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$W"' EXIT
{ . "$HERE/../../lib/testlib-config-isolation.sh" && isolate_himmel_config "$W"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

mkdir -p "$W/repo/scripts/handover" "$W/repo/scripts/lib" "$W/repo/scripts/lanes/lib" "$W/handover/inbox/.cursor" "$W/bin" "$W/proc" "$W/home" "$W/projects/p" "$W/chief-work/chain"

cat > "$W/repo/scripts/handover/queue-lock.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  heartbeat) exit 0 ;;
  status) printf '%s\n' free; exit 0 ;;
esac
exit 2
STUB
printf '#!/usr/bin/env bash\nprintf "%%s\\n" 28\n' > "$W/repo/scripts/context-fill.sh"
cat > "$W/bin/date" <<'STUB'
#!/usr/bin/env bash
case "$1" in +%H:%M) printf '%s\n' 12:34 ;; *) /bin/date "$@" ;; esac
STUB
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/bin/atq"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/gh"
printf '#!/usr/bin/env bash\ncat "$PS_FIXTURE"\n' > "$W/bin/ps"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/bun"
printf '%s\n' '    1     0 40-00:00:01 /sbin/init' > "$W/ps-none.txt"
cp "$HERE/../../lanes/ceiling-conformance.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh"
cp "$HERE/../../lanes/lib/claude-sessions.sh" "$W/repo/scripts/lanes/lib/claude-sessions.sh"
cat > "$W/repo/scripts/lib/usage-preflight.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/8' >&2
printf '%s\n' PROCEED
STUB
chmod +x "$W/repo/scripts/handover/queue-lock.sh" "$W/repo/scripts/context-fill.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh" "$W/repo/scripts/lib/usage-preflight.sh" "$W/bin/"*
printf '%s\n' '{"five_hour":{"utilization":30},"seven_day":{"utilization":28}}' > "$W/bank.json"

export PATH="$W/bin:$PATH"
export HOME="$W/home"
export TICK_CIGUARD_PROBE="$W/no-ci-probe" TICK_REDMAIN_PROBE="$W/no-redmain-probe"
export HIMMEL_VMLEASE_PROBE="$W/no-vmlease-probe" HIMMEL_VMRUN_PROBE="$W/no-vmrun-probe"
export TICK_SECTION_WAIT=0
export HANDOVER_DIR="$W/handover" REPO="$W/repo" TICK_TMPDIR="$W" PS_FIXTURE="$W/ps-none.txt"
export TICK_BANK_CACHE_FILE="$W/bank.json" TICK_STATE_DIR="$W/state" CLAUDE_SESSIONS_PROC="$W/proc" TICK_FLEET_CENSUS_TTL=0
export TICK_LAUNCH_DIR="$W/chief-work" TICK_PROJECTS_DIR="$W/projects"
export TOKEN=t WORKERS=''
export HIMMEL_RELEASE_STATE_DIR="$W/releases" USER_SLUG=tester
mkdir -p "$HIMMEL_RELEASE_STATE_DIR"

printf '#!/bin/sh\necho "$@" >> "%s/state-asked"\ncat "%s/state.json"\nexit "${TICK_RMQ_EXIT:-0}"\n' "$W" "$W" > "$W/rmq-probe.sh"
printf '#!/bin/sh\necho "$@" >> "%s/rmrun-ran"\n' "$W" > "$W/rmrun-probe.sh"
export TICK_RMQ_PROBE="$W/rmq-probe.sh" TICK_RMQ_EXIT=0 TICK_RMRUN_PROBE="$W/rmrun-probe.sh" TICK_RMRUN_LAUNCHER=env

ago() { /bin/date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%SZ; }
state() { printf '{"status":"OK","versions":["v1.1.3","v1.1.4"],"lease":%s,"requests":{"open":%s,"claimed":[],"oldest_open":%s}}\n' "$3" "$1" "$2" > "$W/state.json"; }
mkdoc() { printf '# chief\nrelease: %s\n' "$1" > "$W/handover/chief.md"; }
reset() { rm -f "$W/rmrun-ran" "$W/state-asked"; rm -rf "$W/state"; }
tick() { bash "$SUT" --doc "$W/handover/chief.md" 2>/dev/null; }
ran() {
    local i=0
    while [ ! -s "$W/rmrun-ran" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$W/rmrun-ran" ] && wc -l < "$W/rmrun-ran" | tr -d ' ' || echo 0
}

mkdoc R1
printf '#!/bin/sh\necho "rm-run boom"\nexit 1\n' > "$W/rmrun-fail.sh"
warns() { printf '%s\n' "$1" | grep -c '^WARN release rm-run failed: exit 1: rm-run boom (log: '; }
records() {
    local f n=0
    for f in "$W/state/tick-rm-run.failed."*; do [ ! -e "$f" ] || n=$((n + 1)); done
    echo "$n"
}
recorded() {
    local i=0
    while [ "$(records)" -lt "${1:-1}" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
}
failing() { TICK_RMRUN_PROBE="$W/$1.sh" bash "$SUT" --doc "$W/handover/chief.md" --emit-fp 2>/dev/null; }
reset; state '["Q-1"]' "\"$(ago 45)\"" null
all="$(failing rmrun-fail)"
recorded
check '9591: an --emit-fp tick leaves the failure unreported' '0 1' "$(warns "$all") $(records)"
all="$(TICK_BOARD_RENDER=1 TICK_FAST=1 tick)"
check '9591: a waiter sample leaves it unreported too' '0 1' "$(warns "$all") $(records)"
all="$(tick)"
check '9591: the next tick warns of the failed rm-run' 1 "$(warns "$all")"
all="$(tick)"
check '9591: and warns once' 0 "$(warns "$all")"
reset; state '["Q-1"]' "\"$(ago 45)\"" null
all="$(tick)"
check '9591: the successful probe ran' 1 "$(ran)"
sleep 1
all="$all
$(tick)"
check '9591: a succeeding rm-run never warns' '0 0' "$(printf '%s\n' "$all" | grep -c '^WARN ') $(records)"

printf '#!/bin/sh\necho "rm-run bang"\nexit 2\n' > "$W/rmrun-fail2.sh"
reset; state '["Q-1"]' "\"$(ago 45)\"" null
TICK_RMRUN_MIN_SECS=0 failing rmrun-fail >/dev/null
recorded 1
TICK_RMRUN_MIN_SECS=0 failing rmrun-fail2 >/dev/null
recorded 2
padded=0 precise=0
for f in "$W/state/tick-rm-run.failed."*; do
    case "$f" in *.[0-9][0-9][0-9][0-9][0-9][0-9][0-9]) padded=$((padded + 1)) ;; esac
    [[ "$f" =~ \.failed\.[0-9]+\.[0-9]{9}\.[0-9]+$ ]] && precise=$((precise + 1))
done
check '9591: a record name pads the process number to seven digits' 2 "$padded"
check '9591: completion time sorts within a second before the process number' 2 "$precise"
all="$(tick)"
check '9591: a second failure before a tick reads the first leaves both to warn of' '1 1' "$(warns "$all") $(printf '%s\n' "$all" | grep -c '^WARN release rm-run failed: exit 2: rm-run bang (log: ')"

cat > "$W/rmrun-own.sh" <<STUB
#!/bin/sh
echo 'rm-run own line'
: > "$W/own-wrote"
i=0
while [ ! -e "$W/other-done" ] && [ "\$i" -lt 600 ]; do sleep 0.1; i=\$((i + 1)); done
exit 1
STUB
printf '#!/bin/sh\necho "rm-run other line"\n' > "$W/rmrun-other.sh"
inlog() { grep -c "^$1\$" "$W/state/tick-rm-run.log" 2>/dev/null; }
reset; state '["Q-1"]' "\"$(ago 45)\"" null
rm -f "$W/own-wrote" "$W/other-done"
TICK_RMRUN_MIN_SECS=0 failing rmrun-own >/dev/null
i=0
while [ ! -e "$W/own-wrote" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
late=0
[ -e "$W/own-wrote" ] || late=1
TICK_RMRUN_MIN_SECS=0 failing rmrun-other >/dev/null
i=0
while [ "$(inlog 'rm-run other line')" != 1 ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ "$(inlog 'rm-run other line')" = 1 ] || late=$((late + 1))
: > "$W/other-done"
recorded
all="$(tick)"
check '9591: a failed run that another run overlaps reports its own last line' '0 1 0' "$late $(printf '%s\n' "$all" | grep -c '^WARN release rm-run failed: exit 1: rm-run own line (log: ') $(printf '%s\n' "$all" | grep -c 'rm-run other line')"
left=0
for f in "$W/state/tick-rm-run.out."*; do [ ! -e "$f" ] || left=$((left + 1)); done
check '9591: and the log holds the output of both runs, with no output file left' '1 1 0' "$(inlog 'rm-run own line') $(inlog 'rm-run other line') $left"

plant() {
    local i=1
    mkdir -p "$W/state"
    while [ "$i" -le "$1" ]; do echo "$i planted" > "$W/state/tick-rm-run.failed.100000000$i.1"; i=$((i + 1)); done
}
shown() { printf '%s\n' "$1" | sed -n 's/^WARN release rm-run failed: exit \([0-9]*\): planted (log: .*$/\1/p' | tr '\n' ' '; }
older() { printf '%s\n' "$1" | sed -n 's/^WARN release rm-run failed: \([0-9]*\) older failures not shown (log: .*$/\1/p'; }
reset; state '[]' null null; plant 5
all="$(tick)"
check '9591: of five failures the newest three are printed' '5 4 3 ' "$(shown "$all")"
check '9591: and the other two are counted and put away' '2 0' "$(older "$all") $(records)"
check '9591: of a batch .reported keeps the newest record' '5 planted' "$(cat "$W/state/tick-rm-run.reported")"
claimed=0
for f in "$W/state/tick-rm-run.claimed."*; do [ ! -e "$f" ] || claimed=$((claimed + 1)); done
check '9591: and no claimed record is left' 0 "$claimed"
reset; state '[]' null null; plant 3
all="$(tick)"
check '9591: three failures print three lines and no count' '3 2 1 ||' "$(shown "$all")|$(older "$all")|"

mkdir -p "$W/racebin"
cat > "$W/racebin/mv" <<STUB
#!/bin/sh
/bin/mv "\$@" || exit \$?
for a; do
    case "\$a" in
        -*) continue ;;
        */tick-rm-run.failed*) echo "9 the other tick's record" > "$W/state/tick-rm-run.reported" ;;
    esac
    break
done
STUB
chmod +x "$W/racebin/mv"
reset; state '["Q-1"]' "\"$(ago 45)\"" null
failing rmrun-fail >/dev/null
recorded
all="$(PATH="$W/racebin:$PATH" tick)"
check '9591: a second tick that replaces .reported does not change what this one prints' '1 0' "$(warns "$all") $(printf '%s\n' "$all" | grep -c "the other tick's record")"

printf '#!/bin/sh\nexit 1\n' > "$W/rmrun-silent.sh"
silent() { printf '%s %s' "$(printf '%s\n' "$1" | grep -c '^WARN release rm-run failed: exit 1:  (log: ')" "$(printf '%s\n' "$1" | grep -c 'earlier output')"; }
for last_line in unfinished finished; do
    reset; state '["Q-1"]' "\"$(ago 45)\"" null
    mkdir -p "$W/state"
    if [ "$last_line" = finished ]; then echo 'earlier output'; else printf 'earlier output'; fi > "$W/state/tick-rm-run.log"
    failing rmrun-silent >/dev/null
    recorded
    all="$(tick)"
    check "9591: a silent failure after a last line left $last_line reports nothing of the run before" '1 0' "$(silent "$all")"
done

outs() {
    local f n=0
    for f in "$W/state/tick-rm-run.out."*; do [ ! -e "$f" ] || n=$((n + 1)); done
    echo "$n"
}
cat > "$W/samepid.sh" <<STUB
#!/bin/sh
echo 'killed run output' > "$W/state/tick-rm-run.out.\$\$"
echo "\$\$" > "$W/samepid"
exec "\$@"
STUB
chmod +x "$W/samepid.sh"
reset; state '["Q-1"]' "\"$(ago 45)\"" null
mkdir -p "$W/state"; rm -f "$W/samepid"
TICK_RMRUN_LAUNCHER="$W/samepid.sh" failing rmrun-fail >/dev/null
recorded
check '9591: a later run with the process number of a killed one leaves its output file whole' 'killed run output' "$(cat "$W/state/tick-rm-run.out.$(cat "$W/samepid" 2>/dev/null)" 2>/dev/null)"
all="$(tick)"
check '9591: and that later run still logs its output and is warned of' '1 1' "$(inlog 'rm-run boom') $(warns "$all")"

for log_state in writable blocked blocked_at_launch; do
    {
        printf '#!/bin/sh\n'
        [ "$log_state" != blocked ] || printf 'rm -f "%s"; mkdir "%s"\n' "$W/state/tick-rm-run.log" "$W/state/tick-rm-run.log"
        printf 'echo "rm-run fine line"\n: > "%s"\n' "$W/fine-ran"
    } > "$W/rmrun-fine.sh"
    reset; state '["Q-1"]' "\"$(ago 45)\"" null
    mkdir -p "$W/state"; rm -f "$W/fine-ran"
    [ "$log_state" != blocked_at_launch ] || mkdir "$W/state/tick-rm-run.log"
    failing rmrun-fine >/dev/null
    i=0
    while [ ! -e "$W/fine-ran" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    if [ "$log_state" = writable ]; then
        i=0
        while { [ "$(inlog 'rm-run fine line')" != 1 ] || [ "$(outs)" != 0 ]; } && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        all="$(tick)"
        check '9591: a succeeding run whose output reaches the log keeps no file and is not warned of' '1 0 0' "$(inlog 'rm-run fine line') $(outs) $(printf '%s\n' "$all" | grep -c '^WARN ')"
    else
        recorded
        all="$(tick)"
        kept="$(printf '%s\n' "$all" | sed -n 's/^WARN release rm-run failed: exit 0: log copy failed, output kept in \(.*\) (log: .*$/\1/p')"
        check "9591: log $log_state leaves a warning naming the successful run's output" '1 rm-run fine line' "$(printf '%s\n' "$all" | grep -c '^WARN release rm-run failed: exit 0: log copy failed, ') $(cat "${kept:-$W/no-kept-file}" 2>/dev/null)"
    fi
done

mkdir -p "$W/mkbin"
printf '#!/bin/sh\ncase "$*" in *tick-rm-run.out.*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$W/mkbin/mktemp"
chmod +x "$W/mkbin/mktemp"
reset; state '["Q-1"]' "\"$(ago 45)\"" null
PATH="$W/mkbin:$PATH" failing rmrun-fail >/dev/null
recorded
all="$(tick)"
check '9591: with no output file to be had the run still runs, logs and is warned of' '1 1 0' "$(printf '%s\n' "$all" | grep -c '^WARN release rm-run failed: exit 1: no file of its own for the output, see the log (log: ') $(inlog 'rm-run boom') $(outs)"

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
