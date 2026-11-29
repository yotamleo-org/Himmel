#!/usr/bin/env bash
# Run: bash scripts/handover/chief-kit/test-chief-wait-t3-waiting.sh
set -u
[ "$(uname -s)" = Linux ] || { echo "SKIP: chief-wait.sh is Linux-only"; exit 0; }
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/chief-wait-t3-waiting.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
mkdir -p "$STUB"
export STUB
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
echo x >> "$STUB/tick.calls"
[ ! -f "$STUB/tick.rc" ] || exit "$(cat "$STUB/tick.rc")"
cat "$STUB/tick.line"
EOF
cat > "$STUB/bank.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/bank"
EOF
cat > "$STUB/no-op.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$STUB/tw.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/tw.calls"
n="$(wc -l < "$STUB/tw.calls" | tr -d '[:space:]')"
[ ! -f "$STUB/tw.sleep" ] || exec sleep 30
src="$STUB/tw.out"; [ ! -f "$STUB/tw.out.$n" ] || src="$STUB/tw.out.$n"
if [ -f "$src" ]; then
    while IFS= read -r line; do
        while [[ $line =~ @NOW-([0-9]+)@ ]]; do
            ts="$(date -u -d "${BASH_REMATCH[1]} seconds ago" +%Y-%m-%dT%H:%M:%SZ)"
            line="${line/@NOW-${BASH_REMATCH[1]}@/$ts}"
        done
        printf '%s\n' "$line"
    done < "$src"
fi
exit "$(cat "$STUB/tw.rc" 2>/dev/null || echo 0)"
EOF
export CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export CHIEF_WAIT_DISPATCH="$STUB/no-dispatch.sh" CHIEF_WAIT_BUDGET="$STUB/no-op.sh"
export WAIT_SWEEP_CMD="$STUB/no-op.sh" WAIT_FOCUS_CMD="$STUB/no-op.sh"
export CHIEF_WAIT_PAGE_CMD="$STUB/no-op.sh" CHIEF_WAIT_PAGE_TIMEOUT=2
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks" HIMMEL_CONFIG_DIR="$WORK/no-conf"
export CHIEF_WAIT_T3_WAITING="$STUB/tw.sh" CHIEF_WAIT_T3_WAITING_TIMEOUT=2 CHIEF_WAIT_T3_WAITING_MIN_IDLE=0
unset HIMMEL_FLAG_AUTO_GO

KEY=HIMMEL
TS=2026-11-28T10:00:00Z
tick_line() {
    printf 'TICK 03:00 hb=1m workers=N1:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=%s%s inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\n' \
        "$1" "${2:+ acts=$2}" > "$STUB/tick.line"
}
tick_line "N1:LIVE"
printf 'PROCEED\n' > "$STUB/bank"
printf 'auto_go\toff\tfeature\tA-1\tA-2\t2099-01-01\tfixture\n' > "$WORK/flags.tsv"; export HIMMEL_FLAGS_TSV="$WORK/flags.tsv"

wait_hb() {
    local n=0
    while [ "$n" -lt 50 ]; do
        grep -q 'key=[0-9a-f]' "$1.wait" 2>/dev/null && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
wait_exit() {
    local n=0
    while [ "$n" -lt 150 ]; do
        if ! kill -0 "$1" 2>/dev/null; then wait "$1"; rc=$?; return; fi
        sleep 0.1; n=$((n + 1))
    done
    rc=running
}
new_inbox() { mkdir -p "$WORK/$1/consoles"; : > "$WORK/$1/consoles/c.md"; printf '%s' "$WORK/$1/consoles/c.md"; }
start() {
    local inbox="$1" out="$2"; shift 2
    bash "$WAIT" "$inbox" "$@" > "$out" 2>"$out.err" &
    WPID=$!
}
stop_waiter() {
    kill "$1" 2>/dev/null
    local n=0
    while kill -0 "$1" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    kill -KILL "$1" 2>/dev/null
    wait "$1" 2>/dev/null
}
count_lines() { [ -f "$1" ] || { echo 0; return; }; wc -l < "$1" | tr -d '[:space:]'; }
calls() { count_lines "$STUB/tw.calls"; }
wait_calls() {
    local n=0
    while [ "$n" -lt 200 ] && [ "$(calls)" -lt "$1" ]; do sleep 0.1; n=$((n + 1)); done
    [ "$(calls)" -ge "$1" ]
}
wait_cond() {
    local n=0
    while [ "$n" -lt 150 ]; do
        "$@" && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
tw_reset() { rm -f "$STUB"/tw.calls "$STUB"/tw.out* "$STUB"/tw.rc "$STUB"/tw.sleep "$STUB"/tick.rc "$STUB"/tick.calls; }
plain() {
    mkdir -p "$WORK/$1"
    FD="$WORK/$1/chief.md"; printf '# chief\n\n## Results\n' > "$FD"
    I="$(new_inbox "$1")"
}
wakes() { grep '^WAKE ' "$1" | paste -sd'|' -; }
row() { printf '%s\t%s\t%s\t%s\n' "$KEY-901" "${1:-a}" "${2:-run:a:1}" "${3:-$TS}"; }
pend_first() { awk 'NR == 1 { print $3 }' "$1.wait.t3waiting.pending" 2>/dev/null; }
have_pending() { [ -s "$1.wait.t3waiting.pending" ]; }
no_pending() { [ ! -e "$1.wait.t3waiting.pending" ]; }
no_wake() { ! grep -q '^WAKE ' "$1"; }

tw_reset; row > "$STUB/tw.out"
plain t1
start "$I" "$WORK/t1.out" --doc "$FD"
wait_exit "$WPID"
check "(T1) an idle named thread wakes the waiter, exit 0" "0" "$rc"
check "(T1) the first line is the wake with its run id and updatedAt" "WAKE t3-waiting $KEY-901 a run=run:a:1 since=$TS" "$(head -n 1 "$WORK/t1.out")"
check "(T1) the tick line follows" "1" "$(grep -c '^TICK ' "$WORK/t1.out")"
check "(T1) the helper was called with --doc" "--doc $FD" "$(head -n 1 "$STUB/tw.calls")"
stop_waiter "$WPID"

start "$I" "$WORK/t2.out" --doc "$FD"
wait_calls 3 || fail "(T2) the helper ran fewer than two more times"
check "(T2) re-armed on the same inbox with the same row: no wake" "" "$(wakes "$WORK/t2.out")"
stop_waiter "$WPID"

tw_reset; row a run:a:1 > "$STUB/tw.out"
plain t3
start "$I" "$WORK/t3a.out" --doc "$FD"; wait_exit "$WPID"; stop_waiter "$WPID"
row a run:a:2 > "$STUB/tw.out"
start "$I" "$WORK/t3b.out" --doc "$FD"; wait_exit "$WPID"
check "(T3) a new run id wakes again" "WAKE t3-waiting $KEY-901 a run=run:a:2 since=$TS" "$(head -n 1 "$WORK/t3b.out")"
stop_waiter "$WPID"
row a run:a:2 2026-11-28T11:00:00Z > "$STUB/tw.out"
start "$I" "$WORK/t3c.out" --doc "$FD"
wait_calls 4 || fail "(T3) the helper did not run twice more"
check "(T3) only updatedAt changes: no wake" "" "$(wakes "$WORK/t3c.out")"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out.1"; : > "$STUB/tw.out.2"; row > "$STUB/tw.out.3"
plain t4
start "$I" "$WORK/t4a.out" --doc "$FD"; wait_exit "$WPID"; stop_waiter "$WPID"
start "$I" "$WORK/t4b.out" --doc "$FD"
wait_calls 4 || fail "(T4) the helper did not run three times"
check "(T4) present, absent, present: one wake in all" "1|" "$(grep -c '^WAKE ' "$WORK/t4a.out")|$(wakes "$WORK/t4b.out")"
stop_waiter "$WPID"

tw_reset; : > "$STUB/tw.out"
plain t5
start "$I" "$WORK/t5.out" --doc "$FD"
wait_calls 2 || fail "(T5) the helper did not run twice"
check "(T5) an empty list: no wake" "" "$(wakes "$WORK/t5.out")"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"
plain t6a
start "$I" "$WORK/t6a.out" --doc "$FD"; wait_exit "$WPID"; stop_waiter "$WPID"
plain t6b
start "$I" "$WORK/t6b.out" --doc "$FD"; wait_exit "$WPID"
check "(T6) a fresh inbox (a successor) wakes on the same row" "WAKE t3-waiting $KEY-901 a run=run:a:1 since=$TS" "$(head -n 1 "$WORK/t6b.out")"
stop_waiter "$WPID"

tw_reset; : > "$STUB/tw.out"; echo 2 > "$STUB/tw.rc"
plain t7
start "$I" "$WORK/t7.out" --doc "$FD"
wait_calls 2 || fail "(T7) the helper did not run twice"
check "(T7) two failed passes: no wake, no seen or pending file" "||" "$(wakes "$WORK/t7.out")|$(ls "$I.wait.t3waiting.seen" 2>/dev/null)|$(ls "$I.wait.t3waiting.pending" 2>/dev/null)"
wait_exit "$WPID"
check "(T7) the third failed pass wakes with unread rc=2" "0|WAKE t3-waiting unread rc=2" "$rc|$(wakes "$WORK/t7.out")"
stop_waiter "$WPID"
start "$I" "$WORK/t7b.out" --doc "$FD"
wait_calls 4 || fail "(T7) the fourth pass did not run"
check "(T7) the fourth failed pass in the streak is quiet" "" "$(wakes "$WORK/t7b.out")"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"; echo 2 > "$STUB/tw.rc"
plain t7r
start "$I" "$WORK/t7r.out" --doc "$FD"
wait_calls 2 || fail "(T7) the row-then-exit-2 stub did not run twice"
check "(T7) a row printed before exit 2 wakes nothing and records nothing" "||" "$(wakes "$WORK/t7r.out")|$(ls "$I.wait.t3waiting.seen" 2>/dev/null)|$(ls "$I.wait.t3waiting.pending" 2>/dev/null)"
stop_waiter "$WPID"

tw_reset; : > "$STUB/tw.out"; : > "$STUB/tw.sleep"
plain t7s
start "$I" "$WORK/t7s.out" --doc "$FD"
wait_exit "$WPID"
check "(T7) a helper that sleeps past the timeout wakes with unread rc=124 on the third pass" "0|WAKE t3-waiting unread rc=124" "$rc|$(wakes "$WORK/t7s.out")"
stop_waiter "$WPID"

tw_reset; : > "$STUB/tw.out"; echo 3 > "$STUB/tw.rc"
plain t7c
printf 'x y 123 0\n' > "$I.wait.t3waiting.pending"
start "$I" "$WORK/t7c.out" --doc "$FD"
wait_calls 3 || fail "(T7) the exit 3 stub did not run three times"
check "(T7) exit 3 never wakes and leaves the pending file byte for byte" "|x y 123 0" "$(wakes "$WORK/t7c.out")|$(cat "$I.wait.t3waiting.pending")"
stop_waiter "$WPID"
tw_reset; printf 'off bucket=salus project=himmel\n' > "$STUB/tw.out"; echo 4 > "$STUB/tw.rc"
plain t7d
printf 'x y 123 0\n' > "$I.wait.t3waiting.pending"
start "$I" "$WORK/t7d.out" --doc "$FD"
wait_calls 3 || fail "(T7) the exit 4 stub did not run three times"
check "(T7) exit 4 never wakes and leaves the pending file byte for byte" "|x y 123 0" "$(wakes "$WORK/t7d.out")|$(cat "$I.wait.t3waiting.pending")"
stop_waiter "$WPID"
check "(T14) the digest holds the off line once, a second exit 4 on the inbox adds none" "1" "$(grep -cxF 't3-waiting off bucket=salus project=himmel' "$I.wait.housekeeping" 2>/dev/null)"
plain t14b
HOUSEKEEPING_DIGEST_SECS=0 start "$I" "$WORK/t14b.out" --doc "$FD"
wait_exit "$WPID"
check "(T14) with the digest off the first exit 4 wakes as the off line, exit 0" "0|WAKE t3-waiting off bucket=salus project=himmel" "$rc|$(wakes "$WORK/t14b.out")"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"
mkdir -p "$WORK/t8"
plain t8
W8="$WORK/t8/HIMMEL-1-N1-a.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$W8"
M8="$WORK/t8/chief.fleet.json"; printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$W8" > "$M8"
: > "$STUB/tw.out.1"
HOUSEKEEPING_DIGEST_SECS=60 start "$I" "$WORK/t8a.out" --doc "$FD" --workers-from "$M8"
wait_hb "$I" || fail "(T8) no baseline heartbeat"
wait_calls 1 || fail "(T8) the baseline pass did not reach the step"
printf 'board prefilled\n' > "$I.wait.housekeeping"; date +%s > "$I.wait.housekeeping.since"
printf -- '- 09:30 LIVE QUESTION which file holds the rule?\n' >> "$W8"
tick_line "N1:LIVE" "N1:LIVE#1"
wait_exit "$WPID"
check "(T8) the worker wake prints and no t3-waiting line" "1|0" "$(grep -c '^WAKE worker-request N1' "$WORK/t8a.out")|$(grep -c 't3-waiting' "$WORK/t8a.out")"
check "(T8) the step did not run on that pass" "1" "$(calls)"
stop_waiter "$WPID"
date +%s | awk '{ print $1 - 1000 }' > "$I.wait.housekeeping.since"
HOUSEKEEPING_DIGEST_SECS=60 start "$I" "$WORK/t8b.out" --doc "$FD" --workers-from "$M8"
wait_exit "$WPID"
check "(T8) the next pass flushes the digest and no t3-waiting line" "1|0|1" "$(grep -c '^WAKE housekeeping' "$WORK/t8b.out")|$(grep -c 't3-waiting' "$WORK/t8b.out")|$(calls)"
stop_waiter "$WPID"
HOUSEKEEPING_DIGEST_SECS=60 start "$I" "$WORK/t8c.out" --doc "$FD" --workers-from "$M8"
wait_exit "$WPID"
check "(T8) the pass after prints the t3-waiting wake" "1" "$(grep -c "^WAKE t3-waiting $KEY-901 a run=run:a:1" "$WORK/t8c.out")"
stop_waiter "$WPID"
tick_line "N1:LIVE"

tw_reset; row > "$STUB/tw.out"
plain t9
mkdir "$I.wait.t3waiting.seen"
start "$I" "$WORK/t9a.out" --doc "$FD"; wait_exit "$WPID"; stop_waiter "$WPID"
start "$I" "$WORK/t9b.out" --doc "$FD"; wait_exit "$WPID"
check "(T9) a seen file that cannot be written: the wake prints, and repeats on the next pass" "1|1" "$(grep -c '^WAKE t3-waiting' "$WORK/t9a.out")|$(grep -c '^WAKE t3-waiting' "$WORK/t9b.out")"
stop_waiter "$WPID"
{ row a run:a:1; row b run:b:1; } > "$STUB/tw.out"
plain t9c
start "$I" "$WORK/t9c.out" --doc "$FD"; wait_exit "$WPID"
check "(T9) two new rows: one block of two wake lines, then the tick line" "WAKE t3-waiting $KEY-901 a run=run:a:1 since=$TS|WAKE t3-waiting $KEY-901 b run=run:b:1 since=$TS" "$(wakes "$WORK/t9c.out")"
check "(T9) and both pairs are recorded" "a run:a:1|b run:b:1" "$(paste -sd'|' "$I.wait.t3waiting.seen")"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"
mkdir -p "$WORK/sentinel"
printf '#!/usr/bin/env bash\ntouch "%s/sentinel/called"\nexit 1\n' "$WORK" > "$WORK/sentinel/t3"; chmod +x "$WORK/sentinel/t3"
mkdir -p "$WORK/pj/himmel"
plain t10
CHIEF_WAIT_T3_WAITING='' T3_SEND_BIN="$WORK/sentinel/t3" T3_SEND_PROJECT="$WORK/pj/himmel" start "$I" "$WORK/t10.out" --doc "$FD"
n=0; while [ "$n" -lt 100 ] && [ "$(count_lines "$STUB/tick.calls")" -lt 3 ]; do sleep 0.1; n=$((n + 1)); done
check "(T10) no helper env under a test tick: the helper stub, the sentinel, the off marker and the digest are all untouched" "0||" "$(calls)|$(ls "$WORK/sentinel/called" "$I.wait.t3waiting.off" 2>/dev/null)|$(cat "$I.wait.housekeeping" 2>/dev/null)"
stop_waiter "$WPID"
plain t10c
CHIEF_WAIT_T3_WAITING="$ROOT/scripts/t3/waiting-threads.sh" T3_SEND_BIN="$WORK/sentinel/t3" T3_SEND_PROJECT="$WORK/pj/himmel" start "$I" "$WORK/t10c.out" --doc "$FD"
wait_cond grep -qx 't3-waiting off bucket=t10c project=himmel' "$I.wait.housekeeping" || fail "(T10 control) no digest line"
check "(T10 control) with the real helper named, the off marker and the digest line appear" "yes|1" "$([ -e "$I.wait.t3waiting.off" ] && echo yes)|$(grep -c '^t3-waiting off bucket=t10c project=himmel$' "$I.wait.housekeeping" 2>/dev/null)"
stop_waiter "$WPID"
check "(T10 control) the gate refused the bucket before any T3 call" "no" "$([ -e "$WORK/sentinel/called" ] && echo yes || echo no)"

tw_reset; row > "$STUB/tw.out"
mkdir -p "$WORK/t11/consoles"; I11="$WORK/t11/consoles/c.md"; : > "$I11"
start "$I11" "$WORK/t11.out"
n=0; while [ "$n" -lt 100 ] && [ "$(count_lines "$STUB/tick.calls")" -lt 3 ]; do sleep 0.1; n=$((n + 1)); done
check "(T11) no --doc: the helper is never called" "0" "$(calls)"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"
plain t12
: > "$I.handover"
start "$I" "$WORK/t12.out" --doc "$FD"
n=0; while [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
check "(T12) a fresh .handover: the helper is never called" "0" "$(calls)"
stop_waiter "$WPID"

tw_reset; row > "$STUB/tw.out"; echo 1 > "$STUB/tick.rc"
plain t13
start "$I" "$WORK/t13.out" --doc "$FD"; wait_exit "$WPID"
check "(T13) a failed tick: the step still runs and the block ends with the tick-fail line" "WAKE t3-waiting $KEY-901 a run=run:a:1 since=$TS|tick-fail samples=1 step=tick-exit:1" "$(head -n 2 "$WORK/t13.out" | paste -sd'|' -)"
stop_waiter "$WPID"

tw_reset; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '@NOW-60@' > "$STUB/tw.out"
plain t15a
CHIEF_WAIT_T3_WAITING_MIN_IDLE=900 start "$I" "$WORK/t15a.out" --doc "$FD"
wait_calls 2 || fail "(T15) the helper did not run twice"
check "(T15) a row 1 minute old does not wake under a 900 s floor" "" "$(wakes "$WORK/t15a.out")"
stop_waiter "$WPID"
printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '@NOW-960@' > "$STUB/tw.out"
rm -f "$STUB/tw.calls"
plain t15b
CHIEF_WAIT_T3_WAITING_MIN_IDLE=900 start "$I" "$WORK/t15b.out" --doc "$FD"; wait_exit "$WPID"
check "(T15) a row 16 minutes old wakes on the first pass" "1|1" "$(grep -c '^WAKE t3-waiting' "$WORK/t15b.out")|$(calls)"
stop_waiter "$WPID"

tw_reset; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '@NOW-1@' > "$STUB/tw.out"
plain t16
CHIEF_WAIT_T3_WAITING_MIN_IDLE=3 start "$I" "$WORK/t16.out" --doc "$FD"
wait_cond have_pending "$I" || fail "(T16) no pending row after the first pass"
E16="$(pend_first "$I")"
wait_exit "$WPID"; X16="$(date +%s)"
check "(T16) a moving updatedAt: no wake on the first pass, a wake once 3 s have passed since the first sighting" "0|yes|yes|1" "$rc|$([ "$(calls)" -ge 2 ] && echo yes)|$([ $((X16 - E16)) -ge 3 ] && echo yes)|$(grep -c '^WAKE t3-waiting' "$WORK/t16.out")"
stop_waiter "$WPID"

tw_reset; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '@NOW-1@' > "$STUB/tw.out"; : > "$STUB/tw.out.2"
plain t17
CHIEF_WAIT_T3_WAITING_MIN_IDLE=6 start "$I" "$WORK/t17.out" --doc "$FD"
wait_cond have_pending "$I" || fail "(T17) no pending row after the first pass"
E17="$(pend_first "$I")"
wait_calls 2 || fail "(T17) the omitting pass did not run"
wait_cond grep -q ' 1$' "$I.wait.t3waiting.pending" || fail "(T17) the omission was not recorded"
check "(T17) a row omitted on one pass keeps its first sighting" "$E17" "$(pend_first "$I")"
wait_exit "$WPID"; X17="$(date +%s)"
check "(T17) and wakes on the first pass at least 6 s after it was first seen" "1|yes" "$(grep -c '^WAKE t3-waiting' "$WORK/t17.out")|$([ $((X17 - E17)) -ge 6 ] && echo yes)"
stop_waiter "$WPID"

tw_reset; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '2026-13-01T00:00:00Z' > "$STUB/tw.out"
plain t18
CHIEF_WAIT_T3_WAITING_MIN_IDLE=3 start "$I" "$WORK/t18.out" --doc "$FD"
wait_cond have_pending "$I" || fail "(T18) no pending row after the first pass"
E18="$(pend_first "$I")"
check "(T18) an updatedAt date cannot parse: no wake on the first pass" "" "$(wakes "$WORK/t18.out")"
wait_exit "$WPID"; X18="$(date +%s)"
check "(T18) it wakes once 3 s have passed since its first sighting" "1|yes" "$(grep -c '^WAKE t3-waiting' "$WORK/t18.out")|$([ $((X18 - E18)) -ge 3 ] && echo yes)"
stop_waiter "$WPID"

tw_reset; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 '@NOW-1@' > "$STUB/tw.out"
: > "$STUB/tw.out.2"; : > "$STUB/tw.out.3"; : > "$STUB/tw.out.4"
plain t19
CHIEF_WAIT_T3_WAITING_MIN_IDLE=6 start "$I" "$WORK/t19.out" --doc "$FD"
wait_cond have_pending "$I" || fail "(T19) no pending row after the first pass"
E19="$(pend_first "$I")"
wait_cond no_pending "$I" || fail "(T19) the pair was not dropped after three absent passes"
wait_cond have_pending "$I" || fail "(T19) the re-sighting was not recorded"
R19="$(pend_first "$I")"
check "(T19) a re-sighting gets a new first-seen epoch and no wake on that pass" "yes|" "$([ "$R19" -gt "$E19" ] && echo yes)|$(wakes "$WORK/t19.out")"
wait_exit "$WPID"; X19="$(date +%s)"
check "(T19) it wakes once 6 s have passed since the re-sighting" "1|yes" "$(grep -c '^WAKE t3-waiting' "$WORK/t19.out")|$([ $((X19 - R19)) -ge 6 ] && echo yes)"
stop_waiter "$WPID"

tw_reset
mkdir -p "$WORK/real/himmel" "$WORK/real/mirror"
FD20="$WORK/real/himmel/chief.md"; printf '# chief\n' > "$FD20"
I20="$(new_inbox t20)"
cat > "$WORK/real/raw-t3" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB/raw.argv"
case "$1 $2" in
  "thread list") cat "$STUB/raw.json" ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$WORK/real/raw-t3"
cat > "$STUB/raw.json" <<JSON
[{"threadId":"e1","title":"$KEY-906 eligible","status":"completed","settled":false,"blockedOnThreadWait":false,"latestRunId":"run:thread:e1:ordinal:4","updatedAt":"$TS"},
 {"threadId":"s1","title":"$KEY-906 settled","status":"completed","settled":true,"blockedOnThreadWait":false,"latestRunId":"run:thread:s1:ordinal:1","updatedAt":"$TS"},
 {"threadId":"z1","title":"$KEY-906 snoozed","status":"completed","settled":false,"snoozed":true,"blockedOnThreadWait":false,"latestRunId":"run:thread:z1:ordinal:1","updatedAt":"$TS"},
 {"threadId":"w1","title":"$KEY-906 on a thread","status":"idle","settled":false,"blockedOnThreadWait":true,"latestRunId":"run:thread:w1:ordinal:1","updatedAt":"$TS"}]
JSON
: > "$STUB/raw.argv"
CHIEF_WAIT_T3_WAITING="$ROOT/scripts/t3/waiting-threads.sh" T3_SEND_BIN="$WORK/real/raw-t3" T3_SEND_PROJECT="$WORK/pj/himmel" \
    HIMMEL_JIRA_MIRROR="$WORK/real/mirror" JIRA_PROJECT_KEY="$KEY" CHIEF_WAIT_T3_WAITING_TIMEOUT=10 \
    start "$I20" "$WORK/t20.out" --doc "$FD20"
wait_exit "$WPID"
check "(T20) the real chain wakes for the eligible thread only" "WAKE t3-waiting $KEY-906 e1 run=run:thread:e1:ordinal:4 since=$TS" "$(wakes "$WORK/t20.out")"
check "(T20) the CLI saw only thread list calls" "yes" "$([ -s "$STUB/raw.argv" ] && ! grep -qvF "thread list --json --project $WORK/pj/himmel" "$STUB/raw.argv" && echo yes)"
stop_waiter "$WPID"

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
