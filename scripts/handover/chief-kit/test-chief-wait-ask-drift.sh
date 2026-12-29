#!/usr/bin/env bash
# Promise: a chief doc that drops an open operator ask no longer wakes the chief
# shellcheck disable=SC2016  # single-quoted stub bodies expand at run time
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
touch_at() { local e=$1; shift; touch -d "@$e" "$@" 2>/dev/null || touch -t "$(date -r "$e" +%Y%m%d%H%M.%S)" "$@"; }
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac; }

TMP_ROOT="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_root)" || { echo "no temp root" >&2; exit 1; }
mkdir -p "$TMP_ROOT"
WORK="$(mktemp -d "$TMP_ROOT/chief-wait-ask-drift-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"; mkdir -p "$STUB"
printf '#!/usr/bin/env bash\ncat "$STUB/tick.line"\n' > "$STUB/tick.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$STUB/budget-off.sh"
export STUB CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh" CHIEF_WAIT_BUDGET="$STUB/budget-off.sh"
export WAIT_SWEEP_CMD="$STUB/off.sh" WAIT_FOCUS_CMD="$STUB/off.sh" CHIEF_WAIT_DISPATCH="$STUB/off.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export CHIEF_WAIT_ASKDRIFT_REWAKE_MIN=60 CHIEF_WAIT_ASKDRIFT_TIMEOUT=20
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks"
printf 'TICK 03:00 hb=1m workers=N1:FREE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:? inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip\n' > "$STUB/tick.line"

mkdir -p "$WORK/in/consoles" "$WORK/bucket"
inbox="$WORK/in/consoles/c.md"; : > "$inbox"
chief="$WORK/bucket/chief.md"
ledger="$WORK/bucket/owed.jsonl"
reset() { rm -f "$inbox".wait*; printf '%s\n' '# chief' > "$chief"; : > "$ledger"; }
run_waiter() {
    bash "$WAIT" "$inbox" --doc "$chief" > "$1" 2>/dev/null &
    local wp=$! n=0
    while [ "$n" -lt "$2" ] && kill -0 "$wp" 2>/dev/null; do
        if [ "${3:-}" = quiet ] && grep -q " pid=$wp .* tick=ok state=waiting" "$inbox.wait" 2>/dev/null; then
            kill "$wp" 2>/dev/null || break
            wait "$wp" 2>/dev/null
            [ ! -s "$1" ]
            return
        fi
        sleep 0.1
        n=$((n+1))
    done
    if kill "$wp" 2>/dev/null; then wait "$wp" 2>/dev/null; return 1; fi
    wait "$wp" 2>/dev/null && [ "${3:-}" != quiet ]
}
woke() { run_waiter "$1" "$2"; }
stayed_quiet() { run_waiter "$1" "$2" quiet; }
add_operator_row() {
    printf '{"op":"add","id":"%s","chief":"A","kind":"ruling","text":"%s","actor":"operator","at":"2026-12-10T10:00:00Z"}\n' "$1" "$2" >> "$ledger"
}
add_ready_row() {
    printf '{"op":"add","id":"%s","chief":"A","kind":"step","text":"%s","actor":"operator","action":"next-step","next_action":"do it","capability":"own-account","due":"2027-02-01","at":"2026-12-10T10:00:00Z"}\n' "$1" "$2" >> "$ledger"
}

reset
add_operator_row o1 'pick the release day'
if woke "$WORK/r1.out" 60; then pass 'an open operator row with no delivered ask wakes the waiter'; else fail 'an open operator row with no delivered ask did not wake'; fi
contains 'RED: the wake names the row' "$(cat "$WORK/r1.out")" 'WAKE waiting-ask-drift o1'
contains 'the wake carries its tick line' "$(cat "$WORK/r1.out")" 'TICK '

if stayed_quiet "$WORK/r2.out" 60; then pass 'a second sample inside the rewake window wakes nothing'; else fail "a second sample inside the rewake window woke or the waiter crashed: $(cat "$WORK/r2.out")"; fi

touch_at "$(( $(date +%s) - 7200 ))" "$inbox.wait.askdrift"
if woke "$WORK/r3.out" 60; then pass 'persistent drift wakes again once the rewake window has passed'; else fail 'persistent drift did not wake after the rewake window'; fi
contains 'the rewake names the row' "$(cat "$WORK/r3.out")" 'WAKE waiting-ask-drift o1'

reset
add_ready_row o1 'pick the release day'
printf '%s\n' '- 10:00 OWED o1 pick the release day' '- 10:01 DELIVERED o1 msg=7 chat=1' >> "$chief"
if stayed_quiet "$WORK/c1.out" 60; then pass 'a doc and ledger that agree wake nothing'; else fail "a doc and ledger that agree woke or the waiter crashed: $(cat "$WORK/c1.out")"; fi
lacks 'no drift wake line is printed when they agree' "$(cat "$WORK/c1.out")" 'waiting-ask-drift'

reset
printf '%s\n' '- 10:00 OWED o2 pick a day' '- 10:01 DELIVERED o2 msg=8 chat=1' >> "$chief"
if woke "$WORK/c2.out" 60; then pass 'a delivered ask whose row is gone wakes the waiter'; else fail 'an orphan ask did not wake'; fi
contains 'the wake names the orphan ask key' "$(cat "$WORK/c2.out")" 'WAKE waiting-ask-drift o2'

reset
add_ready_row o1 'pick the release day'
if woke "$WORK/m1.out" 60 && [ -e "$inbox.wait.askdrift" ]; then pass 'the first drift wake leaves the marker'; else fail 'the first drift wake failed or left no marker'; fi
printf '%s\n' '- 10:00 OWED o1 pick the release day' '- 10:01 DELIVERED o1 msg=7 chat=1' >> "$chief"
if stayed_quiet "$WORK/m2.out" 60 && [ ! -e "$inbox.wait.askdrift" ]; then pass 'agreeing sets clear the marker'; else fail 'agreeing sets left the marker in place or the waiter crashed'; fi

reset
rm -f "$ledger"
printf '%s\n' '- 10:00 OWED o3 sign it' '- 10:01 DELIVERED o3 msg=9 chat=1' >> "$chief"
if stayed_quiet "$WORK/n1.out" 60; then pass 'a receipted ask in a chief with no owed ledger wakes nothing'; else fail "a receipted ask with no owed ledger woke or the waiter crashed: $(cat "$WORK/n1.out")"; fi

reset
rm -f "$ledger"
printf '%s\n' '- 10:00 OWED o4 sign it' '- 10:01Z DELIVERED o4 msg=10 chat=1' >> "$chief"
if stayed_quiet "$WORK/n2.out" 60; then pass 'a Z-stamped receipt in a chief with no owed ledger wakes nothing'; else fail "a Z-stamped receipt with no owed ledger woke or the waiter crashed: $(cat "$WORK/n2.out")"; fi

if [ "$fails" -eq 0 ]; then echo 'ALL PASS'; else echo "$fails FAILED"; exit 1; fi
