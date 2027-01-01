#!/usr/bin/env bash
# test-chief-wait-r0.sh — Exercises chief-wait.sh's script relay (R0): with
# --doc and --workers-from, a worker whose tails= turns WRAPPED (or whose acts= turns
# MERGED) is wrapped by the waiter itself through worker-event.sh, with no wake:
KP=HIMMEL
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}
contains() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac
}
lacks() {
    case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/chief-wait-r0-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
mkdir -p "$STUB"
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
# tick.seq (see tick_seq): each sample pops its first line, the last one stands
if [ -s "$STUB/tick.seq" ]; then
    head -n 1 "$STUB/tick.seq"
    if [ "$(wc -l < "$STUB/tick.seq")" -gt 1 ]; then
        tail -n +2 "$STUB/tick.seq" > "$STUB/tick.seq.new" && mv "$STUB/tick.seq.new" "$STUB/tick.seq"
    fi
else
    cat "$STUB/tick.line"
fi
EOF
cat > "$STUB/bank.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/bank"
EOF
cat > "$STUB/worker-event.sh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB/le.calls" 2>/dev/null || echo 0) + 1 ))
# the waiter's heartbeat epoch as this call starts, then the call count
sed -n 's/^hb=\([0-9]*\) .*/\1/p' "$HB_FILE" > "$STUB/le.hb.$n" 2>/dev/null
echo "$n" > "$STUB/le.calls"
printf '%s\n' "$*" > "$STUB/le.args"
printf '%s\n' "$(( ${_CHIEF_RELAY_UNTIL:-0} - $(date +%s) ))" > "$STUB/le.left"
cat > "$STUB/le.stdin"
cp "$STUB/le.stdin" "$STUB/le.stdin.$n"
[ -f "$STUB/le.sleep" ] && sleep "$(cat "$STUB/le.sleep")"
if [ -f "$STUB/le.timeout-once" ]; then rm -f "$STUB/le.timeout-once"; exit 124; fi
if [ -f "$STUB/le.retry-first" ] && grep -q '^N1 ' "$STUB/le.stdin"; then
    printf 'ESCALATE wrap-merged-failed rc=3 close-wrapped-worker: refusing - queue lock held\n'
    exit 10
fi
# le.by-marker: a WRAPPED line answers le.wrap-out / le.wrap-rc (default: rc 10 ambiguous-label), any other line falls through
if [ -f "$STUB/le.by-marker" ] && grep -q ' WRAPPED' "$STUB/le.stdin"; then
    if [ -f "$STUB/le.wrap-out" ]; then cat "$STUB/le.wrap-out"; else printf 'ESCALATE ambiguous-label\n'; fi
    if [ -f "$STUB/le.wrap-rc" ]; then exit "$(cat "$STUB/le.wrap-rc")"; fi
    exit 10
fi
# le.out.<n> / le.rc.<n>: the n-th call answers from its own file instead of le.out / le.rc
if [ -f "$STUB/le.out.$n" ] && [ ! -f "$STUB/le.echo" ]; then
    cat "$STUB/le.out.$n"
    if [ -f "$STUB/le.rc.$n" ]; then exit "$(cat "$STUB/le.rc.$n")"; fi
    exit "$(cat "$STUB/le.rc")"
fi
# le.rm: act like wrap-merged, drop N1 from the manifest and from the tick line
if [ -f "$STUB/le.rm" ]; then
    jq -c '.workers |= map(select(.label != "N1"))' "$4" > "$4.tmp" && mv "$4.tmp" "$4"
    rm -f "$STUB/tick.seq"
    cp "$STUB/tick.after" "$STUB/tick.line.new" && mv "$STUB/tick.line.new" "$STUB/tick.line"
fi
if [ -f "$STUB/le.echo" ]; then printf 'ESCALATE unfiled-residual: %s\n' "$(cat "$STUB/le.stdin")"
else cat "$STUB/le.out"; fi
if [ -f "$STUB/le.rc.$n" ]; then exit "$(cat "$STUB/le.rc.$n")"; fi
exit "$(cat "$STUB/le.rc")"
EOF
cat > "$STUB/budget-off.sh" <<'EOF'
#!/usr/bin/env bash
exit 2
EOF
export STUB
export CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh"
export CHIEF_WAIT_WORKER_EVENT="$STUB/worker-event.sh" CHIEF_WAIT_BUDGET="$STUB/budget-off.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/sweep-off.sh"
export WAIT_SWEEP_CMD="$STUB/sweep-off.sh" WAIT_FOCUS_CMD="$STUB/sweep-off.sh"
export CHIEF_WAIT_DISPATCH="$STUB/no-dispatch.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks"

tick_text() {
    printf 'TICK 03:00 hb=1m workers=N1:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=%s%s inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none\n' \
        "$1" "${2:+ acts=$2}"
}
tick_line() { tick_text "$@" > "$STUB/tick.line.new" && mv "$STUB/tick.line.new" "$STUB/tick.line"; }
tick_seq() {
    : > "$STUB/tick.seq.new"
    for l in "$@"; do printf '%s\n' "$l" >> "$STUB/tick.seq.new"; done
    mv "$STUB/tick.seq.new" "$STUB/tick.seq"
}
reset_stub() { rm -f "$STUB"/le.* "$STUB/tick.seq"; tick_line "N1:LIVE"; printf 'PROCEED\n' > "$STUB/bank"; printf 'HANDLED wrap-merged N1\n' > "$STUB/le.out"; echo 0 > "$STUB/le.rc"; }
wait_hb() {
    n=0
    while [ "$n" -lt 600 ]; do
        grep -q 'key=[0-9a-f]' "$1.wait" 2>/dev/null && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
wait_exit() {
    n=0
    while [ "$n" -lt "${2:-80}" ]; do
        if ! kill -0 "$1" 2>/dev/null; then wait "$1"; rc=$?; return; fi
        sleep 0.1; n=$((n + 1))
    done
    rc=running
}
wait_wake() { wait_exit "$1" 600; }
fleet() {
    mkdir -p "$WORK/$1/consoles"; I="$WORK/$1/consoles/c.md"; : > "$I"
    D="$WORK/$1/chief.md"; printf '# chief\n' > "$D"
    L="$WORK/$1/$KP-1-N1-a.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$L"
    M="$WORK/$1/chief.fleet.json"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$L" > "$M"
    export HB_FILE="$I.wait"
}
start() {
    local inbox="$1" out="$2"; shift 2
    bash "$WAIT" "$inbox" "$@" > "$out" 2>"$out.err" &
    WPID=$!
}
stop_waiter() {
    local n=0
    kill "$WPID" 2>/dev/null
    while [ "$n" -lt 100 ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$WPID" 2>/dev/null; then
        fail "(teardown) the waiter outlived its SIGTERM by 10 s"
        kill -9 "$WPID" 2>/dev/null
    fi
    wait "$WPID" 2>/dev/null
}

fleet2() {
    fleet "$1"
    L2="$WORK/$1/$KP-2-N2-b.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$L2"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"}]}\n' "$L" "$L2" > "$M"
}
fleet3() {
    fleet2 "$1"
    L3="$WORK/$1/$KP-3-N3-c.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$L3"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"},{"doc":"%s","label":"N3"}]}\n' "$L" "$L2" "$L3" > "$M"
    printf 'N1\t0\nN2\t0\nN3\t0\n' > "$I.wait.ready"
}
wait_call() {
    local k=0
    while [ "$k" -lt "${2:-80}" ] && [ ! -s "$STUB/le.stdin.$1" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; k=$((k + 1)); done
}

REAL_TIMEOUT="$(command -v timeout)"
export REAL_TIMEOUT
mkdir -p "$WORK/bin"
cat > "$WORK/bin/timeout" <<'EOF'
#!/usr/bin/env bash
if [ "$#" -ge 5 ] && [ "$4" = bash ] && [ "$5" = "$CHIEF_WAIT_WORKER_EVENT" ]; then
    bound="$(printf '%d.%02d' "$(($3 / 100))" "$(($3 % 100))")"
    [ ! -f "$STUB/le.timeout" ] || bound=0.1
    shift 3
    exec "$REAL_TIMEOUT" -k 1 "$bound" "$@"
fi
exec "$REAL_TIMEOUT" "$@"
EOF
chmod +x "$WORK/bin/timeout"
relay_path="$PATH"
export PATH="$WORK/bin:$PATH"
reset_stub
fleet r0k
echo 1.2 > "$STUB/le.sleep"
start "$I" "$WORK/r0k.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0k) no baseline heartbeat"
printf -- '- 10:00 READY #2566 abcdef GREEN\n- 10:30 MERGED #2566 → abcdef01\n- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED" "N1:MERGED#2566"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$I.wait.digest" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
check "(r0k) the slow wrap finishes beyond the old bound" "HANDLED wrap-merged N1" "$(cat "$I.wait.le-N1" 2>/dev/null)"
check "(r0k) WRAPPED is parsed and labelled, not an empty bullet" "N1 WRAPPED — done" "$(cat "$STUB/le.stdin" 2>/dev/null)"
r0k_left="$(cat "$STUB/le.left" 2>/dev/null)"
check "(r0k) 11402 F2: the relay hands down when it ends" "inside" "$([ "${r0k_left:-0}" -gt 200 ] && [ "${r0k_left:-0}" -le 240 ] && echo inside || echo "left $r0k_left")"
check "(r0k) the completed wrap is recorded in the digest" "N1 wrap-merged 2566" "$(cat "$I.wait.digest" 2>/dev/null)"
check "(r0k) no chief wake" "" "$(cat "$WORK/r0k.out")"
stop_waiter

reset_stub
fleet r0l
echo 10 > "$STUB/le.sleep"
: > "$STUB/le.timeout"
start "$I" "$WORK/r0l.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0l) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
check "(r0l) a silent timeout wakes the chief" "0" "$rc"
contains "(r0l) the wake explains the timeout" "$(head -n 1 "$WORK/r0l.out")" "WAKE worker-event ESCALATE relay-timeout N1 rc=124"
contains "(r0l) the wake names the output artifact" "$(head -n 1 "$WORK/r0l.out")" "out=$I.wait.le-N1"
if test -s "$I.wait.le-N1"; then pass "(r0l) test -s on the out file"; else fail "(r0l) test -s on the out file"; fi
contains "(r0l) the out file explains the timeout" "$(cat "$I.wait.le-N1" 2>/dev/null)" "ESCALATE relay-timeout N1 rc=124"
stop_waiter

reset_stub
fleet r0t
: > "$STUB/le.timeout-once"
start "$I" "$WORK/r0t.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0t) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$I.wait.digest" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
check "(r0t) the close is attempted again after the timeout" "2" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0t) the second attempt is recorded in the digest" "N1 wrap-merged -" "$(cat "$I.wait.digest" 2>/dev/null)"
sleep 2.5
check "(r0t) it is not repeated after rc 0" "2" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0t) the one timeout wakes nothing" "" "$(cat "$WORK/r0t.out")"
stop_waiter
# shellcheck disable=SC2016
check "(r0m) bound under stop guard" 1 "$(grep -cE 'timeout -k 5 ([1-9][0-9]|1[0-9][0-9]|2[0-8][0-9]) bash "\$leg_event_cmd"' "$WAIT")"
check "(r0n) header names relay bound" 1 "$(sed -n '/^#.*The relay adds at most one$/,+1p' "$WAIT" | grep -c '240 s')"

for event_rc in 7 137; do
    reset_stub
    fleet "r0o-$event_rc"
    echo "$event_rc" > "$STUB/le.rc"; : > "$STUB/le.out"
    start "$I" "$WORK/r0o-$event_rc.out" --doc "$D" --workers-from "$M"
    wait_hb "$I" || fail "(r0o) no baseline heartbeat"
    printf -- '- 11:00 WRAPPED — done\n' >> "$L"; tick_line "N1:WRAPPED"
    wait_wake "$WPID"
    check "(r0o) rc $event_rc wakes" 0 "$rc"
    if [ "$event_rc" -eq 7 ]; then
        contains "(r0o) rc named" "$(head -n 1 "$WORK/r0o-$event_rc.out")" "ESCALATE relay-failed N1 rc=7"
    else
        contains "(r0o) SIGKILL named" "$(head -n 1 "$WORK/r0o-$event_rc.out")" "ESCALATE relay-timeout N1 rc=137"
    fi
    if test -s "$I.wait.le-N1"; then pass "(r0o) rc $event_rc artifact has a reason"; else fail "(r0o) rc $event_rc artifact has a reason"; fi
    stop_waiter
done
reset_stub
fleet r0o-output
echo 7 > "$STUB/le.rc"; printf 'worker-event failed during close\n' > "$STUB/le.out"
start "$I" "$WORK/r0o-output.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0o) no output-case heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"; tick_line "N1:WRAPPED"
wait_wake "$WPID"
contains "(r0o) an output-bearing failure still records its rc" "$(head -n 1 "$WORK/r0o-output.out")" "rc=7 out=$I.wait.le-N1"
stop_waiter

for relay_mode in handled retry; do
    reset_stub
    fleet2 "r0p-$relay_mode"
    echo 1.2 > "$STUB/le.sleep"
    if [ "$relay_mode" = retry ]; then
        printf 'ESCALATE wrap-merged-failed rc=3 close-wrapped-worker: refusing - queue lock held\n' > "$STUB/le.out"
        echo 10 > "$STUB/le.rc"
    fi
    tick_line "N1:LIVE,N2:LIVE"
    start "$I" "$WORK/r0p-$relay_mode.out" --doc "$D" --workers-from "$M"
    wait_hb "$I" || fail "(r0p) no baseline heartbeat"
    printf -- '- 11:00 WRAPPED — done\n' >> "$L"; printf -- '- 11:00 WRAPPED — done\n' >> "$L2"
    tick_line "N1:WRAPPED,N2:WRAPPED"
    n=0
    while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.calls" ]; do sleep 0.1; n=$((n + 1)); done
    printf -- '- 03:45 [telegram from=1 chat=2] urgent\n' >> "$I"
    wait_wake "$WPID"
    check "(r0p) Telegram wakes after one $relay_mode call" 0 "$rc"
    check "(r0p) $relay_mode leaves the second wrap for the next sample" 1 "$(cat "$STUB/le.calls" 2>/dev/null)"
    check "(r0p) the $relay_mode wake is Telegram" "WAKE telegram" "$(head -n 1 "$WORK/r0p-$relay_mode.out")"
    stop_waiter
done

reset_stub
fleet2 r0q
: > "$STUB/le.retry-first"
printf 'HANDLED wrap-merged N2\n' > "$STUB/le.out"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
printf -- '- 11:00 WRAPPED — done\n' >> "$L2"
tick_line "N1:WRAPPED,N2:WRAPPED"
start "$I" "$WORK/r0q.out" --doc "$D" --workers-from "$M"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin.3" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
check "(r0q) first sample attempts N1" "N1 WRAPPED — done" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
check "(r0q) next sample reaches N2 despite N1 retry" "N2 WRAPPED — done" "$(cat "$STUB/le.stdin.2" 2>/dev/null)"
check "(r0q) later worker completes its wrap" "N2 wrap-merged -" "$(cat "$I.wait.digest" 2>/dev/null)"
check "(r0q) N1 stays retryable after N2 completes" "N1 WRAPPED — done" "$(cat "$STUB/le.stdin.3" 2>/dev/null)"
stop_waiter

reset_stub
fleet2 r0r
: > "$STUB/le.retry-first"
echo 1.2 > "$STUB/le.sleep"
printf 'HANDLED wrap-merged N2\n' > "$STUB/le.out"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
printf -- '- 11:00 WRAPPED — done\n' >> "$L2"
printf 'N999\n' > "$I.wait.r0-next"
tick_line "N1:WRAPPED,N2:WRAPPED"
start "$I" "$WORK/r0r-first.out" --doc "$D" --workers-from "$M"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin.1" ]; do sleep 0.1; n=$((n + 1)); done
printf -- '- 03:45 [telegram from=1 chat=2] first\n' >> "$I"
wait_wake "$WPID"
check "(r0r) stale cursor starts in plain order" "N1 WRAPPED — done" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
check "(r0r) first waiter yields after one retry" 1 "$(cat "$STUB/le.calls" 2>/dev/null)"
stop_waiter
start "$I" "$WORK/r0r-rearm.out" --doc "$D" --workers-from "$M"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin.2" ]; do sleep 0.1; n=$((n + 1)); done
printf -- '- 03:46 [telegram from=1 chat=2] second\n' >> "$I"
wait_wake "$WPID"
check "(r0r) re-armed waiter starts with N2" "N2 WRAPPED — done" "$(cat "$STUB/le.stdin.2" 2>/dev/null)"
contains "(r0r) later worker wraps across re-arm" "$(cat "$WORK/r0r-rearm.out")" "absorbed since last wake: wraps=1 (N2)"
stop_waiter

export HIMMEL_CONFIG_DIR="$WORK/no-conf"
READY_A='- 10:00 READY 2566 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa GREEN'
READY_B='- 10:30 READY 2567 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb GREEN'

reset_stub
fleet r0s4
printf -- '%s\n' "$READY_A" >> "$L"
printf 'N1\t99\n' > "$I.wait.ready"
printf 'ESCALATE other-reason 3 x\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0s4.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s4) no baseline heartbeat"
sleep 2.5
check "(r0s4) a stale cursor past the end does not replay the old READY" "" "$(cat "$STUB/le.calls" 2>/dev/null)"
printf -- '%s\n' "$READY_B" >> "$L"
wait_wake "$WPID"
check "(r0s4) a READY written after the reset is relayed" "N1 READY 2567 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb GREEN" "$(cat "$STUB/le.stdin" 2>/dev/null)"
stop_waiter

reset_stub
fleet r0s8
printf 'ESCALATE other-reason 3 x\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf 'N1\t40\n' > "$I.wait.ready"
printf '{"schema":1,"workers":[]}\n' > "$M"
start "$I" "$WORK/r0s8.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s8) no baseline heartbeat"
sleep 1.5
printf '# worker\n- 10:30 LIVE — restarted\n%s\n' "$READY_A" > "$L"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$L" > "$M.new" && mv "$M.new" "$M"
n=0
while [ "$n" -lt 600 ] && [ "$(awk -F'\t' '$1 == "N1" { c = $2 } END { print c }' "$I.wait.ready" 2>/dev/null)" != 3 ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
check "(r0s8) a returning label's stale cursor does not replay its READY" "" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0s8) its cursor starts over at the document's last READY" "3" "$(awk -F'\t' '$1 == "N1" { c = $2 } END { print c }' "$I.wait.ready" 2>/dev/null)"
printf -- '%s\n' "$READY_B" >> "$L"
wait_wake "$WPID"
check "(r0s8) a READY written after the restart is relayed" "N1 READY 2567 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb GREEN" "$(cat "$STUB/le.stdin" 2>/dev/null)"
stop_waiter

reset_stub
fleet r0s5
printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0s5.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s5) no baseline heartbeat"
L2="$WORK/r0s5/$KP-2-N2-b.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$L2"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"}]}\n' "$L" "$L2" > "$M.new" && mv "$M.new" "$M"
printf -- '%s\n%s\n' "$READY_A" "$READY_B" >> "$L"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin.1" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
printf -- '- 10:40 READY 2568 cccccccccccccccccccccccccccccccccccccccc GREEN\n' >> "$L2"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin.3" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
check "(r0s5) N2's READY, written while N1's backlog drained, is relayed" "N2 READY 2568 cccccccccccccccccccccccccccccccccccccccc GREEN" "$(cat "$STUB/le.stdin.3" 2>/dev/null)"
stop_waiter

reset_stub
fleet r0s3
printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0s3.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s3) no baseline heartbeat"
printf -- '%s\n- 10:01 LIVE — waiting on CI\n' "$READY_A" >> "$L"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$STUB/le.stdin" ]; do sleep 0.1; n=$((n + 1)); done
sleep 2.5
check "(r0s3) one worker-event call" "1" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0s3) the call carries the READY bullet, labelled" "N1 READY 2566 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa GREEN" "$(cat "$STUB/le.stdin" 2>/dev/null)"
check "(r0s3) ESCALATE marker-READY is no wake" "" "$(cat "$WORK/r0s3.out")"
check "(r0s3) no digest line" "" "$(cat "$I.wait.digest" 2>/dev/null)"
check "(r0s3) the cursor moves past the READY" "N1	5" "$(cat "$I.wait.ready" 2>/dev/null)"
stop_waiter
reset_stub
printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0s3-rearm.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s3) no re-arm heartbeat"
sleep 2.5
check "(r0s3) the same READY is not handed on twice" "" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0s3) no wake on a re-arm" "" "$(cat "$WORK/r0s3-rearm.out")"
stop_waiter

reset_stub
fleet r0s6
printf 'usage: worker-event.sh --doc <chief doc> --fleet <manifest> <message-file | ->\n' > "$STUB/le.out"; echo 2 > "$STUB/le.rc"
start "$I" "$WORK/r0s6.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s6) no baseline heartbeat"
printf -- '%s\n- 10:01 LIVE — waiting on CI\n' "$READY_A" >> "$L"
wait_wake "$WPID"
check "(r0s6) a failed hand-on wakes the chief" "0" "$rc"
contains "(r0s6) the wake names the failure" "$(head -n 1 "$WORK/r0s6.out")" "WAKE worker-event usage: worker-event.sh"
stop_waiter

reset_stub
fleet r0s7
printf 'ESCALATE other-reason rc=1 x\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0s7.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0s7) no baseline heartbeat"
printf -- '%s\n- 10:01 LIVE — waiting on CI\n' "$READY_A" >> "$L"
wait_wake "$WPID"
check "(r0s7) another rc 10 answer to a READY is one WAKE worker-event" "1" "$(grep -c '^WAKE worker-event ESCALATE other-reason rc=1 x rc=10 ' "$WORK/r0s7.out")"
stop_waiter

H_C="$(printf '%040d' 0 | tr 0 c)"
READY_C="- 21:36 READY 6010 $H_C GREEN"
WRAP_P='- 21:30 WRAPPED — paused'
WRAP_C='- 21:40 WRAPPED — PR 6010 left open, READY written'
WRAP_OUT_RETRY='ESCALATE close-wrapped-failed rc=6 subtree alive'
RETRYABLE='ESCALATE series-find-failed rc=3 x'

reset_stub; fleet3 r1b
: > "$STUB/le.by-marker"; printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n' "$WRAP_P" >> "$L"; printf -- '%s\n' "$WRAP_P" >> "$L2"
tick_line "N1:WRAPPED,N2:WRAPPED,N3:LIVE"
start "$I" "$WORK/r1b.out" --doc "$D" --workers-from "$M"
wait_call 1 600
check "(10901-r1b) with no READY the first call is N1's wrap" "N1 WRAPPED — paused" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
wait_wake "$WPID"
stop_waiter
start "$I" "$WORK/r1b2.out" --doc "$D" --workers-from "$M"
wait_call 2 600
check "(10901-r1b) after a re-arm the second call is N2's wrap" "N2 WRAPPED — paused" "$(cat "$STUB/le.stdin.2" 2>/dev/null)"
stop_waiter

reset_stub; fleet3 r1c
: > "$STUB/le.by-marker"; printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n%s\n' "$READY_C" "$WRAP_C" >> "$L3"
tick_line "N1:LIVE,N2:LIVE,N3:WRAPPED"
start "$I" "$WORK/r1c.out" --doc "$D" --workers-from "$M"
wait_wake "$WPID"
check "(10901-r1c) the wrapped worker's wrap goes first" "N3 WRAPPED — PR 6010 left open, READY written" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
stop_waiter
start "$I" "$WORK/r1c2.out" --doc "$D" --workers-from "$M"
wait_call 2 600
check "(10901-r1c) its READY is still relayed after the wrap" "N3 READY 6010 $H_C GREEN" "$(cat "$STUB/le.stdin.2" 2>/dev/null)"
stop_waiter

reset_stub; fleet3 r1g
: > "$STUB/le.by-marker"; printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf '%s\n' "$WRAP_OUT_RETRY" > "$STUB/le.wrap-out"; echo 10 > "$STUB/le.wrap-rc"
printf -- '%s\n%s\n' "$READY_C" "$WRAP_C" >> "$L3"
tick_line "N1:LIVE,N2:LIVE,N3:WRAPPED"
start "$I" "$WORK/r1g.out" --doc "$D" --workers-from "$M"
wait_call 2 600
check "(10901-r1g) the first call is the wrap" "N3 WRAPPED — PR 6010 left open, READY written" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
check "(10901-r1g) the second call is the wrap again" "N3 WRAPPED — PR 6010 left open, READY written" "$(cat "$STUB/le.stdin.2" 2>/dev/null)"
check "(10901-r1g) no call carries N3's READY while the wrap retries" "0" "$(cat "$STUB"/le.stdin.* 2>/dev/null | grep -c '^N3 READY ')"
stop_waiter

reset_stub; fleet3 r1d
: > "$STUB/le.retry-first"; printf '%s\n' "$RETRYABLE" > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n' "$WRAP_P" >> "$L"; printf -- '%s\n' "$WRAP_P" >> "$L2"; printf -- '%s\n' "$READY_C" >> "$L3"
tick_line "N1:WRAPPED,N2:WRAPPED,N3:READY"
start "$I" "$WORK/r1d.out" --doc "$D" --workers-from "$M"
wait_call 3 600
check "(10901-r1d) N2's wrap is one of the first three calls" "1" "$(cat "$STUB/le.stdin.1" "$STUB/le.stdin.2" "$STUB/le.stdin.3" 2>/dev/null | grep -c '^N2 WRAPPED — paused$')"
r1d_s1="$(cat "$STUB/le.stdin.1" 2>/dev/null)"; r1d_s2="$(cat "$STUB/le.stdin.2" 2>/dev/null)"; r1d_s3="$(cat "$STUB/le.stdin.3" 2>/dev/null)"
r1d_same=0
if [ "$r1d_s1" = "$r1d_s2" ] || [ "$r1d_s2" = "$r1d_s3" ]; then r1d_same=1; fi
check "(10901-r1d) no two consecutive calls are equal" "0" "$r1d_same"
stop_waiter

reset_stub; fleet3 r1e
printf 'ESCALATE marker-READY\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n' "$WRAP_P" >> "$L"; printf -- '%s\n' "$WRAP_P" >> "$L2"; printf -- '%s\n' "$READY_C" >> "$L3"
tick_line "N1:WRAPPED,N2:WRAPPED,N3:READY"
start "$I" "$WORK/r1e.out" --doc "$D" --workers-from "$M"
wait_call 1 600
check "(10901-r1e) the first call is N1's wrap" "N1 WRAPPED — paused" "$(cat "$STUB/le.stdin.1" 2>/dev/null)"
stop_waiter

reset_stub; fleet3 r1k
: > "$STUB/le.by-marker"; printf '%s\n' "$RETRYABLE" > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n' "$WRAP_P" >> "$L"
printf -- '%s\n%s\n' "$READY_C" "$WRAP_C" >> "$L3"
printf 'N3 WRAPPED %s\n' "$(printf '%s\n' "$WRAP_C" | cksum | cut -d' ' -f1)" > "$I.wait.r0"
printf 'N3\n' > "$I.wait.r0-next"
tick_line "N1:WRAPPED,N2:LIVE,N3:WRAPPED"
start "$I" "$WORK/r1k.out" --doc "$D" --workers-from "$M"
wait_call 3 600
check "(10901-r1k) N1's wrap is one of the first two calls" "1" "$(cat "$STUB/le.stdin.1" "$STUB/le.stdin.2" 2>/dev/null | grep -c '^N1 WRAPPED')"
stop_waiter

reset_stub; fleet3 r1n
printf '%s\n' "$RETRYABLE" > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
printf -- '%s\n- 21:38 MERGED #6010 → abcdef01\n' "$READY_C" >> "$L3"
tick_line "N1:LIVE,N2:LIVE,N3:READY" "N3:MERGED#1"
start "$I" "$WORK/r1n.out" --doc "$D" --workers-from "$M"
wait_call 4 600
for c in 1 3; do check "(10901-r1n) call $c is N3's MERGED" "N3 MERGED #6010 → abcdef01" "$(cat "$STUB/le.stdin.$c" 2>/dev/null)"; done
for c in 2 4; do check "(10901-r1n) call $c is N3's READY" "N3 READY 6010 $H_C GREEN" "$(cat "$STUB/le.stdin.$c" 2>/dev/null)"; done
stop_waiter

r0s_run() {
    reset_stub; fleet "$1"
    printf '%s\n' "$2" > "$STUB/le.out"; echo "$3" > "$STUB/le.rc"
    start "$I" "$WORK/$1.out" --doc "$D" --workers-from "$M"
    wait_hb "$I" || fail "($1) no baseline heartbeat"
    printf -- '%s\n- 10:01 LIVE — waiting on CI\n' "$READY_A" >> "$L"
    wait_wake "$WPID"
}

CHIEF_WAIT_STREAM_SERVICE=1 r0s_run r2f 'ESCALATE other-reason 3 x' 10
check "(10901-r2f) stream: one worker-event call" "1" "$(cat "$STUB/le.calls" 2>/dev/null)"
contains "(10901-r2f) stream: line 1 is the plain worker-event wake" "$(head -n 1 "$WORK/r2f.out")" "WAKE worker-event ESCALATE other-reason 3 x"
stop_waiter

export PATH="$relay_path"
if [ "${1:-}" = --wrap-relay ]; then
    if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
    exit 0
fi

reset_stub
fleet r0a
start "$I" "$WORK/r0a.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0a) no baseline heartbeat"
printf -- '- 10:00 READY #2566 abcdef GREEN\n- 10:30 MERGED #2566 → abcdef01\n' >> "$L"
tick_line "N1:LIVE" "N1:MERGED#1"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$I.wait.digest" ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
wait_exit "$WPID"
check "(r0a) a handled MERGED does not wake the chief" "running" "$rc"
check "(r0a) and prints nothing" "" "$(cat "$WORK/r0a.out")"
check "(r0a) worker-event ran once" "1" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0a) on the bullet, labelled" "N1 MERGED #2566 → abcdef01" "$(cat "$STUB/le.stdin" 2>/dev/null)"
check "(r0a) with the chief doc and the manifest" "--doc $D --fleet $M -" "$(cat "$STUB/le.args" 2>/dev/null)"
check "(r0a) the digest names the worker and the PR" "N1 wrap-merged 2566" "$(cat "$I.wait.digest" 2>/dev/null)"
printf -- '- 03:45 [telegram from=1 chat=2] hello\n' >> "$I"
wait_wake "$WPID"
check "(r0a) the next wake prints the digest" "$(printf 'WAKE telegram\n- 03:45 [telegram from=1 chat=2] hello\nabsorbed since last wake: wraps=1 (N1) merged=1 (#2566)')" "$(cat "$WORK/r0a.out")"
check "(r0a) and clears it" "" "$(cat "$I.wait.digest" 2>/dev/null)"
stop_waiter

reset_stub
fleet r0b
printf 'ESCALATE ambiguous-label\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0b.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0b) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — N1 done, N2 next\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
check "(r0b) an ESCALATE wakes (rc 0)" "0" "$rc"
check "(r0b) naming worker-event, the line and the out file" "WAKE worker-event ESCALATE ambiguous-label rc=10 out=$I.wait.le-N1" "$(head -n 1 "$WORK/r0b.out")"
check "(r0b) then the tick line" "$(cat "$STUB/tick.line")" "$(sed -n 2p "$WORK/r0b.out")"
check "(r0b) the out file holds worker-event's output" "ESCALATE ambiguous-label" "$(cat "$I.wait.le-N1" 2>/dev/null)"
start "$I" "$WORK/r0b2.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0b) no re-arm baseline heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(r0b) a re-arm does not wake for the same bullet" "running" "$rc"
check "(r0b) nor runs worker-event again" "1" "$(cat "$STUB/le.calls" 2>/dev/null)"
stop_waiter

reset_stub
fleet r0c
printf 'ESCALATE wrap-merged-failed rc=3 close-wrapped-worker: refusing - queue lock held\n' > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
HOUSEKEEPING_DIGEST_SECS=0 start "$I" "$WORK/r0c.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0c) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
lacks "(r0c) a lock-held refusal is not a worker-event wake" "$(cat "$WORK/r0c.out")" "WAKE worker-event"
check "(r0c) it was asked again on the next sample" "2" "$(cat "$STUB/le.calls" 2>/dev/null)"
check "(r0c) the standing refusal falls back to the tick wake" "WAKE tick changed=tails usage=PROCEED" "$(head -n 1 "$WORK/r0c.out")"
stop_waiter

reset_stub
fleet r0h
printf 'ESCALATE wrap-merged-failed rc=3 close-wrapped-worker: refusing - queue lock held\n' > "$STUB/le.out"; echo 124 > "$STUB/le.rc"
start "$I" "$WORK/r0h.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0h) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
check "(r0h) rc 124 is a worker-event wake, not a retry" "WAKE worker-event ESCALATE wrap-merged-failed rc=3 close-wrapped-worker: refusing - queue lock held rc=124 out=$I.wait.le-N1" "$(head -n 1 "$WORK/r0h.out")"
stop_waiter

for r0w in "6:log failed: append-results.sh" "7:board failed: board.mjs --doc x --changed"; do
    reset_stub
    fleet "r0w${r0w%%:*}"
    printf 'ESCALATE wrap-merged-failed rc=%s wrap-merged: step %s\n' "${r0w%%:*}" "${r0w#*:}" > "$STUB/le.out"; echo 10 > "$STUB/le.rc"
    start "$I" "$WORK/r0w.out" --doc "$D" --workers-from "$M"
    wait_hb "$I" || fail "(r0w) no baseline heartbeat"
    printf -- '- 11:00 MERGED #2566 → abcdef01 done\n' >> "$L"
    tick_line "N1:LIVE" "N1:MERGED#2566"
    wait_wake "$WPID"
    check "(r0w) rc ${r0w%%:*} step ${r0w#*:} wakes at once" "WAKE worker-event ESCALATE wrap-merged-failed rc=${r0w%%:*} wrap-merged: step ${r0w#*:} rc=10 out=$I.wait.le-N1" "$(head -n 1 "$WORK/r0w.out")"
    stop_waiter
done

reset_stub
fleet r0d
touch "$STUB/le.echo"; echo 10 > "$STUB/le.rc"
start "$I" "$WORK/r0d.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0d) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — quoted BD-N1-f14f9339 deferred\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
check "(r0d) the escalate wakes (rc 0)" "0" "$rc"
lacks "(r0d) worker-event never sees the token" "$(cat "$STUB/le.stdin" 2>/dev/null)" "f14f9339"
lacks "(r0d) the wake carries no token" "$(cat "$WORK/r0d.out")" "f14f9339"
lacks "(r0d) the out file carries no token" "$(cat "$I.wait.le-N1" 2>/dev/null)" "f14f9339"
stop_waiter

reset_stub
fleet r0e
HOUSEKEEPING_DIGEST_SECS=0 start "$I" "$WORK/r0e.out" --doc "$D" --workers "$L"
wait_hb "$I" || fail "(r0e) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_line "N1:WRAPPED"
wait_wake "$WPID"
check "(r0e) the tick change wakes as before" "WAKE tick changed=tails usage=PROCEED" "$(head -n 1 "$WORK/r0e.out")"
check "(r0e) worker-event never ran" "" "$(cat "$STUB/le.calls" 2>/dev/null)"
stop_waiter

reset_stub
fleet2 r0f
tick_line "N1:LIVE,N2:LIVE"
start "$I" "$WORK/r0f.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0f) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_seq "$(tick_text "N1:LIVE,N2:BLOCKED")" "$(tick_text "N1:WRAPPED,N2:BLOCKED")"
wait_wake "$WPID"
check "(r0f) N2's change wakes (rc 0)" "0" "$rc"
check "(r0f) as a tick wake on tails" "WAKE tick changed=tails usage=PROCEED" "$(head -n 1 "$WORK/r0f.out")"
contains "(r0f) BLOCKED wakes before the wrap sample" "$(cat "$WORK/r0f.out")" "tails=N1:LIVE,N2:BLOCKED"
check "(r0f) the relay has not seen the wrap yet" "" "$(cat "$STUB/le.calls" 2>/dev/null)"
stop_waiter
start "$I" "$WORK/r0f2.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0f) no re-arm heartbeat"
n=0
while [ "$n" -lt 600 ] && [ ! -s "$I.wait.digest" ]; do sleep 0.1; n=$((n + 1)); done
check "(r0f) the re-arm absorbs the wrap once" "1" "$(cat "$STUB/le.calls" 2>/dev/null)"
contains "(r0f) the pending wrap is recorded" "$(cat "$I.wait.digest" 2>/dev/null)" "N1 wrap-merged"
printf -- '- 03:45 [telegram from=1 chat=2] flush\n' >> "$I"
wait_wake "$WPID"
check "(r0f) the next Telegram wake exits (rc 0)" "0" "$rc"
check "(r0f) the wake is Telegram" "WAKE telegram" "$(head -n 1 "$WORK/r0f2.out")"
contains "(r0f) the absorbed N1 wrap is delivered after re-arm" "$(cat "$WORK/r0f2.out")" "absorbed since last wake: wraps=1 (N1)"
check "(r0f) the delivered digest is cleared" "" "$(cat "$I.wait.digest" 2>/dev/null)"
stop_waiter

reset_stub
fleet2 r0g
tick_line "N1:LIVE,N2:LIVE"
start "$I" "$WORK/r0g.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0g) no baseline heartbeat"
tick_text "N2:BLOCKED" > "$STUB/tick.after"; touch "$STUB/le.rm"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_seq "$(tick_text "N1:WRAPPED,N2:BLOCKED")"
wait_wake "$WPID"
check "(r0g) N2's change wakes (rc 0)" "0" "$rc"
check "(r0g) as a tick wake on tails" "WAKE tick changed=tails usage=PROCEED" "$(head -n 1 "$WORK/r0g.out")"
check "(r0g) the relay dropped N1 from the manifest" "N2" "$(jq -r '.workers[].label' "$M")"
stop_waiter

reset_stub
fleet2 r0i
tick_line "N1:LIVE,N2:LIVE"
start "$I" "$WORK/r0i.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0i) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"
tick_seq "$(tick_text "N1:WRAPPED,N2:LIVE") closable=1"
wait_wake "$WPID"
check "(r0i) the closable rise wakes (rc 0)" "0" "$rc"
check "(r0i) as a tick wake on closable" "WAKE tick changed=closable usage=PROCEED" "$(head -n 1 "$WORK/r0i.out")"
stop_waiter

reset_stub
fleet2 r0j
echo 1.2 > "$STUB/le.sleep"
tick_line "N1:LIVE,N2:LIVE"
start "$I" "$WORK/r0j.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(r0j) no baseline heartbeat"
printf -- '- 11:00 WRAPPED — done\n' >> "$L"; printf -- '- 11:00 WRAPPED — done\n' >> "$L2"
tick_seq "$(tick_text "N1:WRAPPED,N2:WRAPPED")"
n=0
while [ "$n" -lt 600 ] && [ "$(cat "$STUB/le.calls" 2>/dev/null)" != 2 ]; do sleep 0.1; n=$((n + 1)); done
check "(r0j) worker-event ran for both wraps" "2" "$(cat "$STUB/le.calls" 2>/dev/null)"
hb1="$(cat "$STUB/le.hb.1" 2>/dev/null)"; hb2="$(cat "$STUB/le.hb.2" 2>/dev/null)"
if [ -n "$hb1" ] && [ -n "$hb2" ] && [ "$hb2" -gt "$hb1" ]; then pass "(r0j) the second call starts under a newer heartbeat"
else fail "(r0j) the second call starts under a newer heartbeat (want '$hb2' > '$hb1')"; fi
stop_waiter

holds_line() {
    tick_line "N1:BLOCKED"
    if [ -n "$1" ]; then
        printf '%s holds=%s\n' "$(cat "$STUB/tick.line")" "$1" > "$STUB/tick.line.new" && mv "$STUB/tick.line.new" "$STUB/tick.line"
    fi
}
reset_stub
holds_line ""
fleet hd
start "$I" "$WORK/hd.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(hd) no baseline heartbeat"
holds_line "N1:25m"
wait_wake "$WPID"
check "(hd) a worker entering the holds set ends the wait" "0" "$rc"
check "(hd) the wake names holds" "WAKE tick changed=holds usage=PROCEED" "$(head -n 1 "$WORK/hd.out")"

start "$I" "$WORK/hd2.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(hd2) no re-arm heartbeat"
holds_line "N1:31m"
wait_exit "$WPID"
check "(hd2) the same hold ageing does not wake again" "running" "$rc"
holds_line "N1:31m,N2:22m"
wait_wake "$WPID"
check "(hd3) a second worker entering wakes" "0" "$rc"
check "(hd3) the wake names holds" "WAKE tick changed=holds usage=PROCEED" "$(head -n 1 "$WORK/hd2.out")"

start "$I" "$WORK/hd4.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(hd4) no re-arm heartbeat"
holds_line "N2:24m"
wait_exit "$WPID"
check "(hd4) a worker leaving the holds set does not wake" "running" "$rc"
holds_line ""
wait_exit "$WPID"
check "(hd5) the set emptying does not wake" "running" "$rc"
stop_waiter

reset_stub
fleet rv
start "$I" "$WORK/rv.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv) no baseline heartbeat"
printf -- '- 10:00 BLOCKED resolve 3628 PRRT_kwDOAb-1 PRRT_kwDOAb_2 — classifier denied the resolve\n' >> "$L"
tick_line "N1:BLOCKED" "N1:BLOCKED#1"
wait_wake "$WPID"
check "(rv) a BLOCKED resolve ends the wait" "0" "$rc"
check "(rv) the wake names worker, PR and thread ids" "WAKE resolve N1 pr=3628 threads=PRRT_kwDOAb-1,PRRT_kwDOAb_2" "$(head -n 1 "$WORK/rv.out")"
check "(rv) then the tick line" "$(cat "$STUB/tick.line")" "$(sed -n 2p "$WORK/rv.out")"
start "$I" "$WORK/rv2.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv) no re-arm heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(rv) a re-arm does not wake for the same bullet" "running" "$rc"
printf -- '- 10:20 BLOCKED resolve 3628 PRRT_kwDOAb-1 — denied again\n' >> "$L"
wait_wake "$WPID"
check "(rv) a later BLOCKED resolve bullet wakes again" "0" "$rc"
check "(rv) naming its own thread" "WAKE resolve N1 pr=3628 threads=PRRT_kwDOAb-1" "$(head -n 1 "$WORK/rv2.out")"
stop_waiter

for neg in 'BLOCKED permission prompt on gh pr merge' 'BLOCKED resolve-later nothing' 'FINDING resolve 3628 PRRT_abc' 'LIVE — BLOCKED resolve 3628 PRRT_abc' 'WRAPPED'; do
    reset_stub
    fleet rvn
    start "$I" "$WORK/rvn.out" --doc "$D" --workers-from "$M"
    wait_hb "$I" || fail "(rv-neg) no baseline heartbeat"
    printf -- '- 10:00 %s\n' "$neg" >> "$L"
    tick_line "N1:LIVE"
    sleep 2.5
    wait_exit "$WPID"
    lacks "(rv-neg) '$neg' is no resolve wake" "$(cat "$WORK/rvn.out")" "WAKE resolve"
    stop_waiter
done

reset_stub
fleet rvr
printf -- '- 10:00 BLOCKED resolve 3628 PRRT_abc — denied\n- 10:10 RESOLVED — ruling received, see chief message\n' >> "$L"
start "$I" "$WORK/rvr.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv-retired) no baseline heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(rv-retired) a retired BLOCKED resolve does not wake" "running" "$rc"
stop_waiter

reset_stub
fleet rvm
printf -- '- 10:00 BLOCKED resolve 3628 PRRT_abc — denied\n- 10:30 MERGED #3628 abc1234 — merged\n' >> "$L"
start "$I" "$WORK/rvm.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv-merged) no baseline heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(rv-merged) a BLOCKED resolve before a MERGED bullet does not wake" "running" "$rc"
stop_waiter

reset_stub
fleet rvp
printf -- '- 10:00 BLOCKED resolve 3628 PRRT_abc — denied\n- 10:40 PARKED-USAGE — weekly cap\n' >> "$L"
start "$I" "$WORK/rvp.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv-parked) no baseline heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(rv-parked) a BLOCKED resolve before a PARKED-USAGE bullet does not wake" "running" "$rc"
stop_waiter

reset_stub
fleet rvb
start "$I" "$WORK/rvb.out" --doc "$D" --workers-from "$M"
wait_hb "$I" || fail "(rv-boundary) no baseline heartbeat"
printf -- '- 10:00 BLOCKED resolve 3628 PRRT_abc — denied\n- 10:10 BLOCKED2 stray note\n' >> "$L"
tick_line "N1:BLOCKED" "N1:BLOCKED#1"
wait_wake "$WPID"
check "(rv-boundary) a BLOCKED2 line does not hide a BLOCKED resolve" "0" "$rc"
check "(rv-boundary) the wake names the resolve" "WAKE resolve N1 pr=3628 threads=PRRT_abc" "$(head -n 1 "$WORK/rvb.out")"
stop_waiter

SZ_NOTE="$HERE/size-override.sh"
reset_stub
fleet sz
export HANDOVER_DIR="$WORK/sz/hroot"; mkdir -p "$HANDOVER_DIR"
start "$I" "$WORK/sz.out"
wait_hb "$I" || fail "(sz) no baseline heartbeat"
sleep 1.5
check "(sz) an empty ledger wakes nothing" "" "$(cat "$WORK/sz.out")"
bash "$SZ_NOTE" note refuse ACME-9201 N921 --files 41 --detail "41 files over the 40-file hard max" --root "$HANDOVER_DIR" >/dev/null 2>&1
wait_wake "$WPID"
check "(sz) a SIZE-ESCALATE row ends the wait" "0" "$rc"
check "(sz) the wake names the size event and the row count" "WAKE size rows=1" "$(head -n 1 "$WORK/sz.out")"
contains "(sz) the wake carries the row" "$(cat "$WORK/sz.out")" "refuse$(printf '\t')ACME-9201$(printf '\t')N921$(printf '\t')41"
contains "(sz) the wake ends with the tick line" "$(cat "$WORK/sz.out")" "TICK 03:00"
start "$I" "$WORK/sz2.out"
wait_hb "$I" || fail "(sz) no re-arm heartbeat"
sleep 2.5
wait_exit "$WPID"
check "(sz) a re-arm does not wake for the same row" "running" "$rc"
bash "$SZ_NOTE" note bulk ACME-9202 N922 --files 120 --detail "bulk: mechanical" --root "$HANDOVER_DIR" >/dev/null 2>&1
wait_wake "$WPID"
check "(sz) a later row wakes again" "0" "$rc"
check "(sz) the second wake counts two rows" "WAKE size rows=2" "$(head -n 1 "$WORK/sz2.out")"
contains "(sz) the second wake carries the new row" "$(cat "$WORK/sz2.out")" "bulk$(printf '\t')ACME-9202"
lacks "(sz) the second wake does not repeat the first row" "$(cat "$WORK/sz2.out")" "ACME-9201"
stop_waiter
unset HANDOVER_DIR

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
