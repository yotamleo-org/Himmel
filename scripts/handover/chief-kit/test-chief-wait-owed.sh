#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted stub bodies expand at run time
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/chief-wait-owed-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"; mkdir -p "$STUB"
printf '#!/usr/bin/env bash\necho x >> "$STUB/ticks"\ncat "$STUB/tick.line"\n' > "$STUB/tick.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$STUB/budget-off.sh"
export STUB CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh" CHIEF_WAIT_BUDGET="$STUB/budget-off.sh"
export WAIT_SWEEP_CMD="$STUB/off.sh" WAIT_FOCUS_CMD="$STUB/off.sh" CHIEF_WAIT_DISPATCH="$STUB/off.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks"
printf 'TICK 03:00 hb=1m workers=N1:FREE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:? inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip\n' > "$STUB/tick.line"

mkdir -p "$WORK/in/consoles"
inbox="$WORK/in/consoles/c.md"; : > "$inbox"
chief="$WORK/chief.md"
reset() { rm -f "$inbox".wait*; printf '%s\n' '# chief' > "$chief"; }
run_waiter() {
    : > "$STUB/ticks"
    bash "$WAIT" "$inbox" --doc "$chief" > "$1" 2>/dev/null &
    local wp=$! n=0
    while [ "$n" -lt 600 ] && [ "$(grep -c x "$STUB/ticks")" -lt "$2" ] && kill -0 "$wp" 2>/dev/null; do sleep 0.1; n=$((n+1)); done
    RW_ALIVE=0
    if kill -0 "$wp" 2>/dev/null; then RW_ALIVE=1; kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null; return 1; fi
    wait "$wp" 2>/dev/null
}

quiet() {
    local rc
    rm -f "$inbox.wait"
    run_waiter "$2" "$3"; rc=$?
    if [ "$rc" -eq 1 ] && [ "$RW_ALIVE" = 1 ] && grep -q 'key=[0-9a-f]' "$inbox.wait" 2>/dev/null; then pass "$1"; else fail "$1 (waiter rc=$rc alive=$RW_ALIVE, heartbeat: $(cat "$inbox.wait" 2>/dev/null))"; fi
}

reset
printf '%s\n' '- 10:00 OWED sig-9608 sign the 9608 spec' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o1.out" 30; then pass 'an OWED item with no receipt wakes the waiter'; else fail 'an OWED item with no receipt did not wake the waiter'; fi
contains 'the wake names the key: WAKE owed-undelivered sig-9608' "$(cat "$WORK/o1.out")" 'WAKE owed-undelivered sig-9608'
CHIEF_WAIT_OWED_SEC=0 quiet 'the same OWED item does not wake again, and a live waiter sampled' "$WORK/o2.out" 4

reset
printf '%s\n' '- 10:00 OWED sig-9609 sign the other spec' >> "$chief"
quiet 'an OWED item younger than 5 minutes does not wake' "$WORK/o3.out" 4
printf 'sig-9609 %s 0\n' "$(( $(date +%s) - 400 ))" > "$inbox.wait.owed"
if run_waiter "$WORK/o4.out" 30; then pass 'an OWED item first seen 400 s ago wakes at the default window'; else fail 'an aged OWED item did not wake'; fi
contains 'the aged wake names it' "$(cat "$WORK/o4.out")" 'WAKE owed-undelivered sig-9609'

reset
printf '%s\n' '- 10:00 OWED sig-9610 sign it' '- 10:01 DELIVERED sig-9610 msg=555 chat=1' >> "$chief"
CHIEF_WAIT_OWED_SEC=0 quiet 'an OWED item with a DELIVERED receipt does not wake' "$WORK/o5.out" 4

reset
printf '%s\n' '- 10:00 OWED sig-9616 sign it' '- 10:01Z DELIVERED sig-9616 msg=561 chat=1' >> "$chief"
CHIEF_WAIT_OWED_SEC=0 quiet 'an OWED item with a UTC-Z DELIVERED receipt does not wake' "$WORK/o5z.out" 4

reset
printf '%s\n' '- 10:00 OWED sig-9611 sign it' '- 10:01 DELIVERED sig-9612 msg=556 chat=1' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o6.out" 30; then pass "another key's receipt does not clear this item"; else fail "another key's receipt cleared sig-9611"; fi
contains 'only the unreceipted key is named' "$(cat "$WORK/o6.out")" 'WAKE owed-undelivered sig-9611'

reset
printf '%s\n' '- 10:00 OWED sig-9613 sign it' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o7.out" 30 && grep -q '^sig-9613 ' "$inbox.wait.owed"; then pass 'the first sight wakes and puts the key in the marker'; else fail 'the first sight neither woke nor marked sig-9613'; fi
printf '%s\n' '- 10:05 DELIVERED sig-9613 msg=557 chat=1' >> "$chief"
CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o8.out" 4 > /dev/null
if [ -e "$inbox.wait.owed" ] && grep -q '^sig-9613 ' "$inbox.wait.owed"; then fail 'a receipted key stayed in the marker'; else pass 'a receipt clears the key from the marker'; fi

reset
printf '%s\n' '- 10:00 OWED a-b sign it' '- 10:00 OWED a-bc sign that' '- 10:01 DELIVERED a-bc msg=558 chat=1' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o9.out" 30; then pass 'a-b is still owed when only a-bc was delivered'; else fail 'the a-bc receipt cleared a-b (prefix match)'; fi
lacks 'a-bc is not named' "$(head -n 1 "$WORK/o9.out")" 'a-bc'

reset
printf '%s\n' '- 10:00 OWED sig-9614 sign it' '- 10:01 DELIVERED sig-9614 msg=560' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o10.out" 30; then pass 'a receipt with no chat field does not clear the item'; else fail 'msg=560 with no chat field cleared sig-9614'; fi
reset
printf '%s\n' '- 10:00 OWED sig-9615 sign it' '- 10:01 DELIVERED sig-9615 msg=559garbage chat=1' >> "$chief"
if CHIEF_WAIT_OWED_SEC=0 run_waiter "$WORK/o11.out" 30; then pass 'a receipt whose message id is not a whole number does not clear the item'; else fail 'msg=559garbage cleared sig-9615'; fi

reset
notification="$(bash "$HERE/owe.sh" add --bucket "$WORK" --chief old-chief --kind step --key fixture-a --text 'overdue step')"
ledger_before="$(cat "$WORK/owed.jsonl")"
printf 'ACTION owed-notify=%s\n' "$notification" >> "$STUB/tick.line"
if run_waiter "$WORK/notification.out" 30; then pass 'an overdue source row wakes the waiter'; else fail 'overdue source row did not wake'; fi
contains 'the wake names the source row' "$(cat "$WORK/notification.out")" "WAKE owed-actions $notification"
if [ "$(cat "$WORK/owed.jsonl")" = "$ledger_before" ]; then pass 'a printed wake leaves the source row open and writes no row'; else fail "a printed wake changed the ledger: $(cat "$WORK/owed.jsonl")"; fi
quiet 'pending chief debt stays quiet across immediate one-shot re-arm' "$WORK/notification-repeat.out" 4
touch -d '2 hours ago' "$inbox.wait.notify" # gnu-ok: the chief waiter is Linux-only
if run_waiter "$WORK/notification-reminder.out" 30; then pass 'pending chief debt reminds after its bounded interval'; else fail 'pending chief debt never reminded'; fi
contains 'the reminder is the same wake line' "$(cat "$WORK/notification-reminder.out")" "WAKE owed-actions $notification"
second="$(bash "$HERE/owe.sh" add --bucket "$WORK" --chief old-chief --kind step --key fixture-b --text 'new overdue step')"
sed -i "s/^ACTION owed-notify=.*/ACTION owed-notify=$notification,$second/" "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
if run_waiter "$WORK/notification-new.out" 30; then pass 'new chief debt wakes before the reminder'; else fail 'new chief debt did not wake'; fi
contains 'the new-debt wake names the new row' "$(cat "$WORK/notification-new.out")" "WAKE owed-actions $notification,$second"
sed -i '/^ACTION owed-notify=/d' "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
reset
! grep -q '^ACTION owed-notify=' "$STUB/tick.line" || fail 'the restart row still names a step in the tick'
quiet 'once the tick stops naming a step it stays quiet after restart' "$WORK/restart.out" 4

reset
printf 'ACTION owed-notify=owe-x11-8\n' >> "$STUB/tick.line"
if run_waiter "$WORK/u1.out" 30; then pass '(10370-u1) a pending owed id wakes on first sight'; else fail '(10370-u1) a pending owed id did not wake'; fi
sed -i '/^ACTION owed-notify=/d' "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
printf 'ACTION owed-events=unknown: reconcile unreadable owed/readiness inputs\n' >> "$STUB/tick.line"
run_waiter "$WORK/u2.out" 4 > /dev/null
if [ -e "$inbox.wait.notify" ]; then pass '(10370-u2) an unknown owed read keeps the reminder marker'; else fail '(10370-u2) an unknown owed read deleted the reminder marker'; fi
sed -i '/^ACTION owed-events=/d' "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
printf 'ACTION owed-notify=owe-x11-8\n' >> "$STUB/tick.line"
quiet '(10370-u3) the same id stays quiet once the owed read recovers' "$WORK/u3.out" 4
sed -i '/^ACTION owed-notify=/d' "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
reset
printf 'ACTION owed-notify=owe-x11-8b\n' >> "$STUB/tick.line"
run_waiter "$WORK/u4.out" 30 > /dev/null
[ -e "$inbox.wait.notify" ] || fail '(10370-u5) setup: the first sight left no marker'
sed -i '/^ACTION owed-notify=/d' "$STUB/tick.line" # gnu-ok: the chief waiter is Linux-only
run_waiter "$WORK/u5.out" 4 > /dev/null
if [ -e "$inbox.wait.notify" ]; then fail '(10370-u5) control: a settled read left the marker'; else pass '(10370-u5) control: an empty owed read still clears the marker'; fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed"; exit 1
