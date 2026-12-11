#!/usr/bin/env bash
# Table/wake integration uses the same offline process fixture as the stream.
set -uo pipefail
touch_at() { local e=$1; shift; touch -d "@$e" "$@" 2>/dev/null || touch -t "$(date -r "$e" +%Y%m%d%H%M.%S)" "$@"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "$(cd "${TMPDIR:-$HOME/himmel_tmp}" && pwd -P)/chief-wait-rules-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

python3 -I "$HERE/test-chief-wait-stream.py" Stream.test_rules_table_is_the_printed_contract Stream.test_station_repair_aged_queue_and_mon_wakes || fails=$((fails + 1))

TABLE="${WAKE_RULES_TABLE:-$HERE/wake-rules.tsv}"
REL="$W/release/R1"
mkdir -p "$REL" "$W/home"
printf '# chief\nrelease: R1\n' > "$W/doc.md"

wr() {
    local inbox="$W/$1" tick="$2" out rc
    shift 2
    out="$(printf '%s\n' "$tick" | env -i PATH="$PATH" HOME="$W/home" "$@" \
        python3 -I "$HERE/wake-rules.py" --inbox "$inbox" --doc "${DOC:-$W/doc.md}" --release-root "$W/release" 2>/dev/null)"
    rc=$?
    printf '%s %s' "$rc" "$out"
}

REPAIR_UNAVAILABLE='WAKE repair off:unread remedy=unavailable; reconcile CLI-owned repair-state record'
QUEUE='WAKE rm-queue rm-queue=1,31m'
MON='WAKE mon monitor down since=1234; inspect bridge monitor/state and monitoring bot/group wiring'
TICK_RQ="TICK workers=0 repair=off:unread rm-queue=1,31m capacity=FULL"

printf '%s' '{"operator_command": "run X"}' > "$REL/repair-state.json"
check 'X11-7 control: an object record gives its remedy' '0 WAKE repair off:unread remedy=run X' "$(wr c1 "$TICK_RQ")"
rm -f "$REL/repair-state.json"
check 'X11-7 control: an absent record is remedy unavailable' "0 $REPAIR_UNAVAILABLE" "$(wr c2 "$TICK_RQ")"
printf '%s' 'not json' > "$REL/repair-state.json"
check 'X11-7 control: a garbled record is remedy unavailable' "0 $REPAIR_UNAVAILABLE" "$(wr c3 "$TICK_RQ")"

for record in '[]' 'null' '"s"' '7' '{"operator_command": null}'; do
    printf '%s' "$record" > "$REL/repair-state.json"
    check "X11-7: record $record is remedy unavailable" "0 $REPAIR_UNAVAILABLE" "$(wr "r-$record" "$TICK_RQ")"
    check "X11-7: record $record leaves the later rm-queue rule running" "0 $QUEUE" "$(wr "r-$record" "$TICK_RQ")"
done

printf '%s' '{"operator_command": "run X"}' > "$REL/repair-state.json"
mkdir -p "$W/dir.md"
printf '\377\376\n' > "$W/binary.md"
for bad in "$W/dir.md" "$W/binary.md" "$W/missing.md"; do
    name="d-$(basename "$bad")"
    check "X11-7: doc $(basename "$bad") is remedy unavailable" "0 $REPAIR_UNAVAILABLE" "$(DOC="$bad" wr "$name" "$TICK_RQ")"
    check "X11-7: doc $(basename "$bad") leaves the later rm-queue rule running" "0 $QUEUE" "$(DOC="$bad" wr "$name" "$TICK_RQ")"
done

TICK_QM='TICK workers=0 rm-queue=1,31m mon-down=1234'
check 'X10-11 control: unset takes the default and the queue is aged' "0 $QUEUE" "$(wr u1 "$TICK_QM")"
check 'X10-11 control: unset leaves the monitor rule running' "0 $MON" "$(wr u1 "$TICK_QM")"
n=0
for bad in '' abc 1.5 -5 ' 12' '1e3'; do
    n=$((n + 1))
    check "X10-11: interval '$bad' takes the default: queue wakes" "0 $QUEUE" "$(wr "i$n" "$TICK_QM" "TICK_RMRUN_MIN_SECS=$bad")"
    check "X10-11: interval '$bad' leaves the monitor rule running" "0 $MON" "$(wr "i$n" "$TICK_QM" "TICK_RMRUN_MIN_SECS=$bad")"
done
check 'X10-11 control: a numeric interval is honoured (1000 makes a 31 minute queue young, the monitor wakes)' "0 $MON" "$(wr n1 "$TICK_QM" TICK_RMRUN_MIN_SECS=1000)"
check 'X10-11 control: a leading zero is decimal like the tick (0800 makes the queue aged)' "0 $QUEUE" "$(wr n2 "$TICK_QM" TICK_RMRUN_MIN_SECS=0800)"

TICK_RM="TICK workers=0 repair=off:unread mon-down=1234"
check 'crash: the monitor rule after a crashed repair rule still wakes' "0 $MON" "$(wr k1 "$TICK_RM" CHIEF_WAIT_REPAIR_REWAKE_MIN=abc)"
check 'crash: a crashed rule is a distinct waiter-error wake naming the rule and the error' '0 WAKE waiter-error wake-rules rule=repair error=ValueError' "$(wr k1 "$TICK_RM" CHIEF_WAIT_REPAIR_REWAKE_MIN=abc)"
check 'crash: the same crash does not wake again' '1 ' "$(wr k1 "$TICK_RM" CHIEF_WAIT_REPAIR_REWAKE_MIN=abc)"
check 'crash: once the setting is repaired the repair wake is back' '0 WAKE repair off:unread remedy=run X' "$(wr k1 "$TICK_RM")"
check 'crash: a crash returning right after the repair wake wakes again' '0 WAKE waiter-error wake-rules rule=repair error=ValueError' "$(wr k1 "$TICK_RM" CHIEF_WAIT_REPAIR_REWAKE_MIN=abc)"

check 'X11-23: the table names rm-blocked as a whole-retain-unknown change key row' \
    "rm-blocked	whole-retain-unknown	change	0	key	absent" "$(awk -F'\t' '$1 == "rm-blocked"' "$TABLE")"

dep_two='TICK workers=0 dependabot=2:12m:6m:#3101,#3102'
check 'W1: a settled set wakes with its PRs and oldest age' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d1 "$dep_two")"
check 'W2: the same set does not wake again' '1 ' "$(wr d1 "$dep_two")"
check 'W3: a smaller set does not wake' '1 ' "$(wr d1 'TICK dependabot=1:12m:12m:#3102')"
check 'W3: a PR that left and came back, with a new one, wakes with all' '0 WAKE dependabot #3101,#3102,#3103 oldest=20m' "$(wr d1 'TICK dependabot=3:20m:6m:#3101,#3102,#3103')"
check 'W4: a fresh inbox holds while the newest PR is young' '1 ' "$(wr d4 'TICK dependabot=3:12m:2m:#3201,#3202,#3203')"
check 'W4: the same set wakes once it has settled' '0 WAKE dependabot #3201,#3202,#3203 oldest=12m' "$(wr d4 'TICK dependabot=3:12m:6m:#3201,#3202,#3203')"
dep_marker="$W/d5.wait.rule-dependabot"
check 'W5 control: the set wakes' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d5 "$dep_two")"
dep_state() { printf '%s %s' "$(stat -c %Y "$W/$1.wait.rule-dependabot" 2>/dev/null || stat -f %m "$W/$1.wait.rule-dependabot")" "$(cat "$W/$1.wait.rule-dependabot")"; }
touch_at "$(( $(date +%s) - 3600 ))" "$dep_marker"
dep_before="$(dep_state d5)"
for dep_bad in '?' skip garbled '2:12m:#3101'; do
    check "W5: dependabot=$dep_bad does not wake" '1 ' "$(wr d5 "TICK dependabot=$dep_bad")"
    check "W5: dependabot=$dep_bad leaves the marker" "$dep_before" "$(dep_state d5)"
done
check 'W5: an absent field does not wake' '1 ' "$(wr d5 'TICK workers=0')"
check 'W5: an absent field clears the marker' gone "$([ -e "$dep_marker" ] && echo there || echo gone)"
check 'W5: the next settled sight wakes' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d5 "$dep_two")"
check 'W6 control: the set wakes' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d6 "$dep_two" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=1)"
touch_at "$(( $(date +%s) - 120 ))" "$W/d6.wait.rule-dependabot"
check 'W6: past the reminder the same set wakes again' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d6 "$dep_two" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=1)"
touch_at "$(( $(date +%s) - 120 ))" "$W/d6.wait.rule-dependabot"
dep_one='TICK dependabot=1:12m:12m:#3102'
check 'W7: past the reminder a smaller set wakes' '0 WAKE dependabot #3102 oldest=12m' "$(wr d6 "$dep_one" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=1)"
check 'W7: and only once' '1 ' "$(wr d6 "$dep_one" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=1)"
dep_marker="$W/d8.wait.rule-dependabot"
check 'W8 control: the set wakes' '0 WAKE dependabot #3101,#3102 oldest=12m' "$(wr d8 "$dep_two" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=3)"
touch_at "$(( $(date +%s) - 120 ))" "$dep_marker"
dep_mtime="$(stat -c %Y "$dep_marker" 2>/dev/null || stat -f %m "$dep_marker")"
check 'W8: a smaller set inside the reminder does not wake' '1 ' "$(wr d8 "$dep_one" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=3)"
check 'W8: the shrink keeps the reminder clock and records the smaller set' "$dep_mtime #3102" "$(dep_state d8)"
touch_at "$(( $(date +%s) - 240 ))" "$dep_marker"
check 'W8: past the reminder the smaller set wakes' '0 WAKE dependabot #3102 oldest=12m' "$(wr d8 "$dep_one" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=3)"
check 'W8: and only once' '1 ' "$(wr d8 "$dep_one" CHIEF_WAIT_DEPENDABOT_REWAKE_MIN=3)"

WT="$W/wt"
mkdir -p "$WT/stub" "$WT/state" "$WT/home" "$WT/in/consoles"
WTI="$WT/in/consoles/c.md"
cat > "$WT/stub/tick.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$(( $(cat "$WT_DIR/ticks" 2>/dev/null || echo 0) + 1 ))" > "$WT_DIR/ticks"
cat "$WT_DIR/tick.line"
EOF
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$WT/stub/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WT/stub/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$WT/stub/budget-off.sh"
WT_BASE='TICK 03:00 hb=1m workers=N1:FREE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:? inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip'
wt_reset() {
    rm -rf "$WT/state" "$WT/ticks" "$WT/out"
    mkdir -p "$WT/state"
    rm -f "$WTI" "$WTI".*
    : > "$WTI"; : > "$WTI.announced"
    printf '# chief\n' > "$WT/chief.md"
    printf '{"schema":1,"workers":[]}\n' > "$WT/fleet.json"
}
wt_start() {
    env -u HOUSEKEEPING_DIGEST_SECS -u CHIEF_WAIT_STREAM_SERVICE \
        WT_DIR="$WT" HOME="$WT/home" TICK_STATE_DIR="$WT/state" CHIEF_WAIT_TICK="$WT/stub/tick.sh" CHIEF_WAIT_USAGE="$WT/stub/bank.sh" \
        CHIEF_WAIT_BUDGET="$WT/stub/budget-off.sh" WAIT_SWEEP_CMD="$WT/stub/off.sh" WAIT_FOCUS_CMD="$WT/stub/off.sh" \
        CHIEF_WAIT_DISPATCH="$WT/stub/off.sh" CHIEF_WAIT_DUTY_CMD="$WT/stub/off.sh" CHIEF_WAIT_STATION="$WT/stub/off.sh" \
        CHIEF_WAIT_PAGE_CMD="$WT/stub/off.sh" CHIEF_WAIT_ORPHAN="$WT/stub/off.sh" CHIEF_WAIT_WORKER_EVENT="$WT/stub/off.sh" \
        HIMMEL_CORE_CHECK_BATCH=off HIMMEL_RELEASE_STATE_DIR="$WT/no-release" HIMMEL_DENIAL_ACK_DIR="$WT/acks" \
        CHIEF_WAIT_INTERVAL=2 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000 \
        bash "$HERE/chief-wait.sh" "$WTI" --doc "$WT/chief.md" --workers-from "$WT/fleet.json" > "$WT/out" 2> "$WT/err" &
    wp=$!
}
wt_settle() {
    local i=0
    while [ "$i" -lt 300 ]; do
        if [ "$(cat "$WT/ticks" 2>/dev/null || echo 0)" -ge 1 ] && ! grep -q 'state=sampling' "$WTI.wait" 2>/dev/null; then return 0; fi
        kill -0 "$wp" 2>/dev/null || return 0
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
wt_finish() {
    local i=0
    while [ "$i" -lt 150 ] && kill -0 "$wp" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
    if kill -0 "$wp" 2>/dev/null; then kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null; WT_OUT="$(cat "$WT/out")"; return 1; fi
    wait "$wp" 2>/dev/null
    local rc=$?
    WT_OUT="$(cat "$WT/out")"
    return "$rc"
}
wt_alive() { if kill -0 "$wp" 2>/dev/null; then echo yes; else echo no; fi; }
wt_has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$2' in '$3')" ;; esac; }
wt_lacks() { case "$3" in *"$2"*) fail "$1 ('$2' in '$3')" ;; *) pass "$1" ;; esac; }
wt_after() {
    if printf '%s\n' "$4" | awk -v h="$2" -v l="$3" '$0 == h { seen = 1; next } seen && index($0, l) == 1 { ok = 1 } END { exit !ok }'; then pass "$1"; else fail "$1 ('$3' not after the line '$2' in '$4')"; fi
}
DIGEST_ROW=$'ACME-1\tR1-1\tno operator needed\t0\t\t'
ASK_ROW=$'ACME-2\tR1-2\toperator must decide\t1\tground\tremedy'
DIGEST_LINE='rm-refused-digest 1 new: ACME-1@R1-1'

wt_reset; printf '%s\n' "$DIGEST_ROW" > "$WT/state/rm-refused-chief.tsv"; printf '%s rm-refused=1:ACME-1\n' "$WT_BASE" > "$WT/tick.line"
wt_start; wt_settle || fail 'RR1: the first pass did not end'
check 'RR1 a digest-only refusal does not wake the waiter' yes "$(wt_alive)"
wt_has 'RR1 the digest line is in the ride buffer' "$DIGEST_LINE" "$(cat "$WTI.wait.housekeeping" 2>/dev/null)"
printf 'telegram line\n' >> "$WTI"
if wt_finish; then
    wt_after 'RR2 the next real wake carries the digest under the look-only header' 'look-only since last wake:' "$DIGEST_LINE" "$WT_OUT"
    wt_lacks 'RR2 no WAKE rm-refused-digest line of its own' 'WAKE rm-refused-digest' "$WT_OUT"
else fail 'RR2: no wake after the telegram line'; fi

wt_reset; printf '%s\n%s\n' "$ASK_ROW" "$DIGEST_ROW" > "$WT/state/rm-refused-chief.tsv"; printf '%s rm-refused=2:ACME-2,ACME-1\n' "$WT_BASE" > "$WT/tick.line"
wt_start
if wt_finish; then
    wt_has 'RR3 control: an operator-asked refusal still wakes at once' 'WAKE rm-refused ACME-2@R1-2' "$WT_OUT"
    wt_after 'RR3 control: the digest rides that wake under the look-only header' 'look-only since last wake:' "$DIGEST_LINE" "$WT_OUT"
    wt_lacks 'RR3 control: the digest has no wake line of its own' 'WAKE rm-refused-digest' "$WT_OUT"
else fail 'RR3 control: no wake for an operator-asked refusal'; fi

wt_reset; printf '%s\n' "$DIGEST_ROW" > "$WT/state/rm-refused-chief.tsv"; printf '%s rm-refused=1:ACME-1\n' "$WT_BASE" > "$WT/tick.line"
mkdir "$WTI.wait.housekeeping"
wt_start
if wt_finish; then wt_has 'RR5 an unwritable ride buffer wakes with the digest line, never loses it' 'WAKE rm-refused-digest 1 new: ACME-1@R1-1' "$WT_OUT"
else fail 'RR5: an unwritable ride buffer did not wake'; fi
rmdir "$WTI.wait.housekeeping"

JL=ACME-9999-PIN-2026-12-02
printf '# worker\n\n## Results\n- 19:00 LIVE — started\n' > "$WT/$JL.md"
wt_reset; printf '{"schema":1,"workers":[{"doc":"%s","label":"%s"}]}\n' "$WT/$JL.md" "$JL" > "$WT/fleet.json"
printf '%s\n' "$WT_BASE" | sed "s/ tails=N1:?/ tails=$JL:LIVE/" > "$WT/tick.line"
wt_start; wt_settle || fail 'RR4: the baseline pass did not end'
printf -- '- 19:10 LIVE JUDGE-REQUEST PR 1 :: judge this head\n' >> "$WT/$JL.md"
if wt_finish; then wt_has 'RR4 a JUDGE-REQUEST worker-request wakes the chief at once' "WAKE worker-request $JL" "$WT_OUT"
else fail 'RR4: a JUDGE-REQUEST did not wake the chief'; fi

check 'VO0: the table names vmorphan as a names enter key row' \
    "vmorphan	names	enter	0	key	absent" "$(awk -F'\t' '$1 == "vmorphan"' "$TABLE")"
wt_ticks() {
    local i=0
    while [ "$i" -lt 300 ]; do
        if [ "$(cat "$WT/ticks" 2>/dev/null || echo 0)" -ge "$1" ] && ! grep -q 'state=sampling' "$WTI.wait" 2>/dev/null; then return 0; fi
        kill -0 "$wp" 2>/dev/null || return 0
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
wt_reset; printf '%s vms=ubuntu_new:N1:3m\n' "$WT_BASE" > "$WT/tick.line"
wt_start; wt_settle || fail 'VO1: the baseline pass did not end'
printf '%s vms=ubuntu_new:N1:3m vmorphan=himmel-gui-1:nolease:90m\n' "$WT_BASE" > "$WT/tick.line"
if wt_finish; then wt_has 'VO1 an orphan entering vmorphan= wakes the chief' 'WAKE tick changed=vmorphan' "$WT_OUT"
else fail 'VO1: an orphan entering vmorphan= did not wake'; fi

wt_reset; printf '%s\n' "$WT_BASE" > "$WT/tick.line"
wt_start; wt_settle || fail 'VO2: the baseline pass did not end'
printf '%s vmorphan=?\n' "$WT_BASE" > "$WT/tick.line"
if wt_finish; then wt_has 'VO2 vmorphan=? (the VMs could not be read) wakes the chief' 'WAKE tick changed=vmorphan' "$WT_OUT"
else fail 'VO2: vmorphan=? did not wake'; fi

wt_reset; printf '%s vms=ubuntu_new:N1:3m vmorphan=himmel-gui-1:nolease:90m\n' "$WT_BASE" > "$WT/tick.line"
wt_start; wt_settle || fail 'VO3: the baseline pass did not end'
n0="$(cat "$WT/ticks")"
printf '%s vms=ubuntu_new:N1:9m vmorphan=himmel-gui-1:nolease:96m\n' "$WT_BASE" > "$WT/tick.line"
wt_ticks "$((n0 + 1))" || fail 'VO3: the next pass did not end'
wt_ticks "$((n0 + 2))" || fail 'VO3: the second pass did not end'
check 'VO3 the same orphan, older, does not wake again' yes "$(wt_alive)"
n0="$(cat "$WT/ticks")"
printf '%s vms=ubuntu_new:N2:1m,himmel-gui-2:N3:4m vmorphan=himmel-gui-1:nolease:97m\n' "$WT_BASE" > "$WT/tick.line"
wt_ticks "$((n0 + 1))" || fail 'VO4: the next pass did not end'
wt_ticks "$((n0 + 2))" || fail 'VO4: the second pass did not end'
check 'VO4 a vms= change alone does not wake' yes "$(wt_alive)"
kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-chief-wait-rules.sh'
    exit 0
fi
printf 'FAIL - test-chief-wait-rules.sh (%s failure(s))\n' "$fails"
exit 1
