#!/usr/bin/env bash
# Linux-only kit (touch -d, /proc).
#
# CHIEF_WAIT overrides the script under test; DUTY_ROWS="D1 D9" runs only those rows.
# Run: bash scripts/handover/chief-kit/test-chief-wait-duty.sh
# shellcheck disable=SC2016  # single-quoted stub bodies expand at run time
set -u
KP=HIMMEL
kp=$(printf %s "$KP" | tr "[:upper:]" "[:lower:]")
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"
SWEEP="$HERE/chief-duty-sweep.sh"
RULES="$HERE/wake-rules.tsv"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
[ "${BASH_SOURCE[0]}" = "$0" ] && [ "${DUTY_PART:-a}" = b ] && DUTY_PART=a
case "${DUTY_PART:-a}" in a|b|all) ;; *) echo "DUTY_PART must be a, b or all (got '$DUTY_PART')" >&2; exit 2 ;; esac
part_of() { case "$1" in HB*|TK*|RD*|PL*) echo b ;; *) echo a ;; esac; }
want() {
    if [ -n "${DUTY_ROWS:-}" ]; then case " $DUTY_ROWS " in *" $1 "*) return 0 ;; esac; return 1; fi
    [ "${DUTY_PART:-a}" = all ] || [ "$(part_of "$1")" = "${DUTY_PART:-a}" ]
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/chief-wait-duty-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"; mkdir -p "$STUB"
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$WORK/ticks" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "$n" > "$WORK/ticks.tmp" && mv "$WORK/ticks.tmp" "$WORK/ticks"
[ ! -f "$WORK/tickrc" ] || exit "$(cat "$WORK/tickrc")"
cat "$STUB/tick.line"
EOF
cat > "$STUB/sweep.sh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$WORK/n" 2>/dev/null || echo 0) + 1 ))
[ ! -e /proc/self/fd/9 ] || : > "$WORK/fd9"
printf '%s' "${CHIEF_DUTY_AUTORUN-unset}" > "$WORK/autorun"
tr '\0' ' ' < "/proc/$PPID/cmdline" > "$WORK/argv"
printf '%s\n' "$n" > "$WORK/n.tmp" && mv "$WORK/n.tmp" "$WORK/n"
[ ! -f "$WORK/sleep" ] || sleep "$(cat "$WORK/sleep")"
f="$WORK/lists/$n"
if [ ! -f "$f" ]; then
    last=$(ls "$WORK/lists" 2>/dev/null | sort -n | tail -n 1)
    f="$WORK/lists/$last"
fi
[ ! -f "$f" ] || cat "$f"
exit "$(cat "$WORK/rc" 2>/dev/null || echo 0)"
EOF
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$STUB/budget-off.sh"
printf 'TICK 03:00 hb=1m workers=N1:FREE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:? inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip\n' > "$STUB/tick.line"

unset CHIEF_WAIT_DUTY_TIMEOUT CHIEF_WAIT_DUTY_AUTORUN CHIEF_DUTY_AUTORUN CHIEF_WAIT_STREAM_SERVICE WORKERS_FROM HOUSEKEEPING_DIGEST_SECS
export WORK STUB CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh" CHIEF_WAIT_BUDGET="$STUB/budget-off.sh"
export WAIT_SWEEP_CMD="$STUB/off.sh" WAIT_FOCUS_CMD="$STUB/off.sh" CHIEF_WAIT_DISPATCH="$STUB/off.sh"
export CHIEF_WAIT_DUTY_CMD="$STUB/sweep.sh" CHIEF_WAIT_PROOF_LAUNCH_CMD=""
export CHIEF_WAIT_INTERVAL=2 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks"

mkdir -p "$WORK/in/consoles"
inbox="$WORK/in/consoles/c.md"
chief="$WORK/chief.md"
manifest="$WORK/fleet.json"
printf '{"workers":[]}\n' > "$manifest"
ARGS=()
R=""

reset() {
    R="$1"
    rm -rf "$WORK/n" "$WORK/ticks" "$WORK/lists" "$WORK/rc" "$WORK/sleep" "$WORK/fd9" "$WORK/autorun" "$WORK/argv" "$WORK/tickrc"
    rm -f "$inbox" "$inbox".*
    : > "$inbox"; : > "$inbox.announced"
    mkdir -p "$WORK/lists"
    printf '# chief\n' > "$chief"
    ARGS=(--doc "$chief" --workers-from "$manifest")
}
lists() { local i=0 l; for l in "$@"; do i=$((i + 1)); if [ -n "$l" ]; then printf '%s\n' "$l" > "$WORK/lists/$i"; else : > "$WORK/lists/$i"; fi; done; }
seed() { local now; now=$(date +%s); printf '%s %s %s %s %s %s\n' "$1" "$2" "$3" "$((now - $4))" "$((now - $5))" "$6" >> "$inbox.wait.duty-state"; }
aged() { seed "$1" "$2" "$3" 2000 1 0; }
count() { cat "$WORK/$1" 2>/dev/null || echo 0; }

start() { bash "$WAIT" "$inbox" ${ARGS[@]+"${ARGS[@]}"} > "$WORK/out" 2> "$WORK/err" & wp=$!; }
finish() {
    local n=0
    while [ "$n" -lt "$1" ] && kill -0 "$wp" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$wp" 2>/dev/null; then kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null; OUT=$(cat "$WORK/out"); return 1; fi
    wait "$wp" 2>/dev/null
    local rc=$?
    OUT=$(cat "$WORK/out")
    return "$rc"
}
after() {
    local i=0
    while [ "$i" -lt 200 ]; do
        if [ "$(count "$1")" -ge "$2" ] && ! grep -q 'state=sampling' "$inbox.wait" 2>/dev/null; then
            printf 'telegram line\n' >> "$inbox"; return 0
        fi
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
woke() {
    start
    if ! finish 200; then fail "$R $2: no wake in 20 s"; return 1; fi
    pass "$R $2: a wake was printed"
    check "$R $2: woke on sweep $1" "$1" "$(count n)"
}
after_sweep() {
    start
    if ! after n "$1"; then fail "$R $2: no sweep ran"; finish 1; return 1; fi
    if ! finish 200; then fail "$R $2: no wake after the inbox line"; return 1; fi
    if [ "$(count n)" != "$1" ]; then fail "$R $2: extra sweep (want $1 got $(count n))"; return 1; fi
    pass "$R $2: ran to sweep $1"
}
after_tick() {
    start
    if ! after ticks "$1"; then fail "$R $2: no tick ran"; finish 1; return 1; fi
    if ! finish 200; then fail "$R $2: no wake after the inbox line"; return 1; fi
    pass "$R $2: ran to tick $1"
}
quiet() {
    after_sweep "$1" "$2" || return 1
    contains "$R $2: ends on the inbox wake" "$OUT" 'WAKE telegram'
    lacks "$R $2: no chief-duty wake" "$OUT" 'WAKE chief-duty'
}

B='DUTY go-owed 12@abcdef0 :: READY holds at the PR head with no GO file (lane native) :: next: x'
C='DUTY ci-masked 14@1234567 :: CI run 9 failed at this head after an earlier green run :: next: x'
Q='DUTY? prs unread'
c_why() { printf 'DUTY ci-masked 14@1234567 :: %s :: next: x' "$1"; }
C_ID='ci-masked 14@1234567'
NEW_C='WAKE chief-duty 1 new=ci-masked:14@1234567'
HDR_RE='chief-duty [0-9]+ as of [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z'
state() { cat "$inbox.wait.duty-state" 2>/dev/null; }

if want D1; then
    reset D1; lists "$C" "$C"
    woke 2 enter
    contains 'D1 the wake names the new id' "$OUT" "$NEW_C"
    contains 'D1 the tick line follows' "$OUT" 'TICK 03:00'
    contains 'D1 the carry header' "$OUT" 'chief-duty 1 as of'
    contains 'D1 the carry line' "$OUT" "$C"
    if printf '%s\n' "$OUT" | grep -qE "^$HDR_RE:\$"; then pass 'D1 the header carries a UTC time and no stale'; else fail "D1 header shape: $OUT"; fi
    quiet 3 'second run'
fi

if want D2; then
    reset D2; lists "$C"
    if after_sweep 1 carry; then
        contains 'D2 the unrelated wake' "$OUT" 'WAKE telegram'
        contains 'D2 carries the header' "$OUT" 'chief-duty 1 as of'
        contains 'D2 carries the line' "$OUT" "$C"
    fi
    quiet 3 'next run'
fi

if want D3; then
    reset D3; lists "$C
$B" "$C" "$C"
    aged ci-masked 14@1234567 -; aged go-owed 12@abcdef0 -
    woke 1 enter
    contains 'D3 both ids wake, sorted' "$OUT" 'WAKE chief-duty 2 new=ci-masked:14@1234567,go-owed:12@abcdef0'
    quiet 3 'the list only shrank'
fi

if want D4; then
    reset D4; lists "$C" "$C" "$Q" "$C" "$C"
    woke 2 enter
    contains 'D4 the first wake' "$OUT" "$NEW_C"
    quiet 5 'an unread flap'
fi

if want D5; then
    reset D5; lists ""
    if after_sweep 1 clean; then lacks 'D5 a clean list carries nothing' "$OUT" 'chief-duty '; fi
fi
if want D5b; then
    reset D5b; lists "$Q"
    if after_sweep 1 'young source'; then lacks 'D5b a young DUTY? line carries nothing' "$OUT" 'chief-duty '; fi
fi

if want D6; then
    reset D6; lists "$C"; printf '30\n' > "$WORK/sleep"
    export CHIEF_WAIT_DUTY_TIMEOUT=2
    start
    i=0; while [ "$i" -lt 100 ] && [ ! -e "$WORK/n" ]; do sleep 0.1; i=$((i + 1)); done
    if [ -e "$WORK/n" ]; then
        printf 'telegram line\n' >> "$inbox"
        if finish 70; then pass 'D6 the inbox wake prints within the bound'; else fail 'D6 no wake within 7 s of the inbox line'; fi
        contains 'D6 the inbox wake' "$OUT" 'WAKE telegram'
        if [ -e "$inbox.wait.duty" ]; then fail 'D6 a cut-off wrote the list'; else pass 'D6 a cut-off writes no list'; fi
        case "$(cat "$inbox.wait.duty-fail" 2>/dev/null)" in
            "124 "*|"137 "*) pass 'D6 duty-fail names the timeout' ;;
            *) fail "D6 duty-fail: $(cat "$inbox.wait.duty-fail" 2>/dev/null)" ;;
        esac
    else
        fail 'D6 no sweep ran'; finish 1
    fi
    unset CHIEF_WAIT_DUTY_TIMEOUT
fi

failing_row() {
    local now
    now=$(date +%s)
    printf '%s\n' "$C" > "$inbox.wait.duty"
    printf '%s - %s %s 1\n' "$C_ID" "$((now - 100))" "$((now - 1))" > "$inbox.wait.duty-state"
    cp "$inbox.wait.duty" "$WORK/duty.before"; cp "$inbox.wait.duty-state" "$WORK/state.before"
    quiet 1 'failing sweep'
    if cmp -s "$WORK/duty.before" "$inbox.wait.duty"; then pass "$1 the list is byte-identical"; else fail "$1 the list changed: $(cat "$inbox.wait.duty" 2>/dev/null)"; fi
    if cmp -s "$WORK/state.before" "$inbox.wait.duty-state"; then pass "$1 the state is byte-identical"; else fail "$1 the state changed: $(state)"; fi
    if [[ $(cat "$inbox.wait.duty-fail" 2>/dev/null) =~ $2 ]]; then
        pass "$1 duty-fail names the rc"
    else
        fail "$1 duty-fail: $(cat "$inbox.wait.duty-fail" 2>/dev/null)"
    fi
}
if want D7; then reset D7; lists ""; printf '1\n' > "$WORK/rc"; failing_row D7 '^1 [0-9]+$'; fi
if want D7b; then reset D7b; lists ""; printf '2\n' > "$WORK/rc"; failing_row D7b '^2 [0-9]+$'; fi
if want D7c; then
    reset D7c; lists ""; printf '30\n' > "$WORK/sleep"
    export CHIEF_WAIT_DUTY_TIMEOUT=1
    failing_row D7c '^(124|137) [0-9]+$'
    unset CHIEF_WAIT_DUTY_TIMEOUT
fi

if want D8; then
    reset D8; lists "$C
DUTY-RAN ci-masked 14@1234567 rerun 9 rc=0" "$C"
    quiet 2 'code-done id'
    reset D8
    j='DUTY judge-running 13@1234567 :: x :: next: x'
    lists "$j" "$j"; aged judge-running 13@1234567 -
    quiet 2 'judge-running never wakes'
    reset D8
    j='DUTY judge-stale 13@1234567 :: x :: next: x'
    lists "$j" "$j"
    woke 2 'judge-stale wakes on its second list, with no minimum age'
    contains 'D8 the judge-stale wake names its id' "$OUT" 'WAKE chief-duty 1 new=judge-stale:13@1234567'
fi

if want D9; then
    reset D9; lists "$C" "" ""
    quiet 3 'a one-list blip'
fi

if want D10; then
    reset D10
    mkdir -p "$WORK/d10/state" "$WORK/d10/go" "$WORK/d10/mirror"
    printf '[]\n' > "$WORK/d10/prs.json"; printf '[]\n' > "$WORK/d10/runs.json"
    printf '# source mirror_age_min=1\n' > "$WORK/d10/dispositions.txt"
    unset CHIEF_WAIT_DUTY_CMD
    export CHIEF_DUTY_SWEEP_PRS="$WORK/d10/prs.json" CHIEF_DUTY_SWEEP_RUNS="$WORK/d10/runs.json" CHIEF_DUTY_SWEEP_GO_ROOT="$WORK/d10/go" \
        CHIEF_DUTY_SWEEP_MIRROR="$WORK/d10/mirror" CHIEF_DUTY_SWEEP_DISPOSITIONS="$WORK/d10/dispositions.txt" CHIEF_DUTY_SWEEP_GH="$STUB/off.sh" \
        TICK_STATE_DIR="$WORK/d10/state" CANCEL_RUNS_PACE_STATE="$WORK/d10/pace"
    if after_tick 2 'default off'; then
        lacks 'D10 no chief-duty line' "$OUT" 'chief-duty '
        if [ -e "$inbox.wait.duty" ]; then fail 'D10 a list file was written'; else pass 'D10 no list file'; fi
        lacks 'D10 no off line' "$OUT" 'chief-duty off:'
    fi
    unset CHIEF_DUTY_SWEEP_PRS CHIEF_DUTY_SWEEP_RUNS CHIEF_DUTY_SWEEP_GO_ROOT CHIEF_DUTY_SWEEP_MIRROR CHIEF_DUTY_SWEEP_DISPOSITIONS \
        CHIEF_DUTY_SWEEP_GH TICK_STATE_DIR CANCEL_RUNS_PACE_STATE
    export CHIEF_WAIT_DUTY_CMD="$STUB/sweep.sh"
fi

if want D11; then
    reset D11; lists "" "$C" "$C"
    seed ci-masked 14@1234567 - 2000 700 1
    woke 3 're-entry after 10 minutes'
    contains 'D11 the returned id wakes' "$OUT" "$NEW_C"
fi

if want D12; then
    reset D12; lists "$C"
    if after_sweep 1 lock; then
        if [ -e "$WORK/fd9" ]; then fail 'D12 the sweep holds fd 9'; else pass 'D12 the sweep sees no fd 9'; fi
    fi
fi

if want D13; then
    reset D13; lists "$B" "$B"
    seed go-owed 12@abcdef0 - 100 1 0
    quiet 2 'a young go-owed'
    reset D13; lists "$B" "$B"
    seed go-owed 12@abcdef0 - 1900 1 0
    woke 1 'a 31 min old go-owed'
    contains 'D13 the old go-owed wakes' "$OUT" 'WAKE chief-duty 1 new=go-owed:12@abcdef0'
fi

if want D13b; then
    reset D13b
    a='DUTY answer-owed N7 :: a BLOCKED with no answer :: next: x'
    lists "$a" "$a"
    seed answer-owed N7 - 1100 1 0
    quiet 2 'a young answer-owed'
    reset D13b; lists "$a" "$a"
    seed answer-owed N7 - 1300 1 0
    woke 1 'a 21 min old answer-owed'
    contains 'D13b the old answer-owed wakes' "$OUT" 'WAKE chief-duty 1 new=answer-owed:N7'
fi

if want D13c; then
    reset D13c
    a='DUTY subchief-successor-owed subchief :: the sub-chief retired (handoff=h.md) and no running thread with a sub-chief title was created since :: next: x'
    lists "$a" "$a"
    seed subchief-successor-owed subchief - 5 1 0
    woke 1 'a standing successor-owed'
    contains 'D13c a retired sub-chief with no successor wakes the chief at once' "$OUT" 'WAKE chief-duty 1 new=subchief-successor-owed:subchief'
fi

if want D14; then
    reset D14
    d='DUTY dispatch-owed ACME-1 :: x :: next: x'
    lists "$d" "$d"; aged dispatch-owed ACME-1 -
    if quiet 2 'dispatch-owed never wakes'; then contains 'D14 dispatch-owed is carried' "$OUT" "$d"; fi
    reset D14
    d='DUTY owed-stale o7 :: x :: next: x'
    lists "$d" "$d"; aged owed-stale o7 -
    if quiet 2 'owed-stale never wakes'; then contains 'D14 owed-stale is carried as its count line' "$OUT" 'DUTY owed-stale x1 (not listed; run the sweep by hand)'; fi
fi

if want D15; then
    reset D15
    printf '%s\n' "$C" > "$inbox.wait.duty"
    printf 'telegram line\n' >> "$inbox"
    woke 0 'a wake before the sample'
    contains 'D15 carries the previous list' "$OUT" "$C"
    if [ -e "$WORK/n" ]; then fail 'D15 a sweep ran first'; else pass 'D15 no sweep ran first'; fi
fi

if want D16; then
    reset D16
    printf '%s\n' "$C" > "$inbox.wait.duty"
    touch -d "@$(( $(date +%s) - 1000 ))" "$inbox.wait.duty"
    printf '1\n' > "$WORK/rc"
    if after_sweep 1 'an old list'; then
        if printf '%s\n' "$OUT" | grep -qE "^$HDR_RE stale:\$"; then pass 'D16 the header reads stale'; else fail "D16 no stale header: $OUT"; fi
    fi
fi

if want D17; then
    reset D17; lists "" ""; printf '1\n' > "$WORK/rc"
    if after_sweep 1 'failing'; then contains 'D17 the failure line' "$OUT" 'chief-duty sweep failing rc=1 since '; fi
    rm -f "$WORK/rc"
    if after_sweep 2 'recovered'; then lacks 'D17 no failure line after a clean sweep' "$OUT" 'chief-duty sweep failing'; fi
fi

if want D18; then
    reset D18; lists "$C" "$(c_why 'CI run 9 failed, now another why text')"
    woke 2 'a changed why text'
    contains 'D18 the id still counts' "$OUT" "$NEW_C"
fi

if want D19; then
    reset D19; lists "$C" "$C"
    export CHIEF_WAIT_STREAM_SERVICE=1
    woke 2 stream
    contains 'D19 the stream wake' "$OUT" "$NEW_C"
    contains 'D19 the stream carry' "$OUT" 'chief-duty 1 as of'
    unset CHIEF_WAIT_STREAM_SERVICE
fi

if want D21; then
    reset D21; lists "$Q"; seed '?' prs - 1000 1 0
    if after_sweep 1 'old source'; then
        contains 'D21 the header counts no item' "$OUT" 'chief-duty 0 as of'
        contains 'D21 the old source is carried' "$OUT" "$Q"
    fi
fi
if want D21b; then
    reset D21b; lists "$Q"; seed '?' prs - 100 1 0
    if after_sweep 1 'young seeded source'; then lacks 'D21b a young source carries nothing' "$OUT" 'chief-duty '; fi
fi
if want D21c; then
    reset D21c; lists 'DUTY? worker N1 unread'
    if after_sweep 1 'worker source'; then
        if state | grep -q '^? worker:N1 - '; then pass 'D21c the worker source is one state line'; else fail "D21c state: $(state)"; fi
    fi
fi
if want D21d; then
    reset D21d; lists ""; seed '?' prs - 1000 1 0
    if after_sweep 1 'recovered source'; then lacks 'D21d a recovered source carries nothing' "$OUT" 'chief-duty '; fi
fi

if want D22; then
    reset D22
    s=$(c_why 'CI run 9 cancelled at this head after a green run; rerun sent')
    lists "$s" "$s"; aged ci-masked 14@1234567 sent
    quiet 2 'phase sent never wakes'
    x=$(c_why 'CI run 9 cancelled x2 at this head after a green run')
    lists "$s" "$s" "$x" "$x"
    woke 4 'cancelled x2 after sent'
    contains 'D22 the moved phase wakes' "$OUT" "$NEW_C"
    reset D22
    s=$(c_why 'CI run 9 cancelled at this head after a green run; held: drain 5m ago')
    lists "$s" "$s"; aged ci-masked 14@1234567 drain
    quiet 2 'phase drain never wakes'
    reset D22
    s=$(c_why 'CI run 9 cancelled at this head after a green run; a rerun is reserved by another sweep, outcome unknown')
    lists "$s" "$s"; aged ci-masked 14@1234567 sent
    quiet 2 'a rerun reserved by another sweep never wakes'
fi

if want D23; then
    reset D23; lists "$C"; ARGS=(--doc "$chief")
    if after_tick 1 'no manifest'; then
        contains 'D23 the off line' "$OUT" 'chief-duty off: no --workers-from'
        if [ -e "$WORK/n" ]; then fail 'D23 the sweep ran'; else pass 'D23 the sweep never runs'; fi
    fi
fi
if want D23b; then
    reset D23b; lists "$C"; ARGS=(--workers-from "$manifest")
    if after_tick 1 'no doc'; then
        contains 'D23b the off line' "$OUT" 'chief-duty off: no --doc'
        if [ -e "$WORK/n" ]; then fail 'D23b the sweep ran'; else pass 'D23b the sweep never runs'; fi
    fi
fi

if want D24; then
    reset D24
    p='DUTY judge-owed 15@7654321 :: judge-pending: x :: next: x'
    a='DUTY judge-owed 15@7654321 :: the push after prior verdict j1 at aaaaaaa is a trust delta :: next: x'
    lists "$p" "$p" "$a" "$a"
    woke 2 'judge pending'
    contains 'D24 the pending judge wakes' "$OUT" 'WAKE chief-duty 1 new=judge-owed:15@7654321'
    woke 4 'judge actionable'
    contains 'D24 the actionable judge wakes again' "$OUT" 'WAKE chief-duty 1 new=judge-owed:15@7654321'
fi

if want D25; then
    reset D25; lists "$C"; seed ci-masked 14@1234567 - 100 1 1
    if after_sweep 1 default; then check 'D25 the sweep sees autorun 0' 0 "$(cat "$WORK/autorun" 2>/dev/null)"; fi
    export CHIEF_WAIT_DUTY_AUTORUN=1
    if after_sweep 2 'waiter autorun on'; then check 'D25 CHIEF_WAIT_DUTY_AUTORUN=1 reads 1' 1 "$(cat "$WORK/autorun" 2>/dev/null)"; fi
    unset CHIEF_WAIT_DUTY_AUTORUN
    export CHIEF_DUTY_AUTORUN=1
    if after_sweep 3 'inherited autorun'; then check "D25 the waiter's own CHIEF_DUTY_AUTORUN is not passed through" 0 "$(cat "$WORK/autorun" 2>/dev/null)"; fi
    unset CHIEF_DUTY_AUTORUN
fi

if want D26; then
    R=D26
    check 'D26 the chief-duty rule row' "$(printf 'chief-duty\tduty-ids-two-lists-kind-age\tenter\t0\tduty-state\tabsent-10m-or-phase')" "$(awk -F'\t' '$1 == "chief-duty"' "$RULES")"
fi

if want D27; then
    reset D27; lists "$C"; seed ci-masked 14@1234567 - 100 1 1
    k=0
    for v in 0 abc -5 1.5 '' 7; do
        k=$((k + 1))
        export CHIEF_WAIT_DUTY_TIMEOUT="$v"
        case "$v" in 7) bound=7 ;; *) bound=60 ;; esac
        rm -f "$WORK/argv"
        if after_sweep "$k" "bound '$v'"; then contains "D27 bound '$v' reads $bound" "$(cat "$WORK/argv" 2>/dev/null)" "-k 2 $bound "; fi
    done
    unset CHIEF_WAIT_DUTY_TIMEOUT
fi

if want D28; then
    reset D28; lists "$C"
    printf 'status-sweep moved=1\n' > "$inbox.wait.housekeeping"
    printf '%s\n' "$(( $(date +%s) - 5 ))" > "$inbox.wait.housekeeping.since"
    export HOUSEKEEPING_DIGEST_SECS=1
    woke 1 housekeeping
    contains 'D28 the housekeeping wake' "$OUT" 'WAKE housekeeping'
    contains 'D28 carries the list' "$OUT" 'chief-duty 1 as of'
    unset HOUSEKEEPING_DIGEST_SECS
fi

if want D29; then
    reset D29; lists "$C"
    printf 'tick changed=prs usage=PROCEED\n' > "$inbox.wait.housekeeping"
    date +%s > "$inbox.wait.housekeeping.since"
    if after_sweep 1 order; then
        order=$(printf '%s\n' "$OUT" | sed -nE 's/^(chief-duty) [0-9]+ as of .*/\1/p; s/^(look-only) since last wake:$/\1/p' | tr '\n' ' ')
        check 'D29 the duty block comes before the look-only block' 'chief-duty look-only ' "$order"
    fi
fi

if want D30; then
    reset D30; lists "$Q" "$Q" "$Q"; seed '?' prs - 2000 1 0
    quiet 3 'an unread source never wakes'
fi

if want D31; then
    reset D31; lists "$C"; printf '1\n' > "$WORK/tickrc"
    if after_tick 2 'failed sample'; then
        if [ -e "$WORK/n" ]; then fail 'D31 a failed sample ran the sweep'; else pass 'D31 a failed sample runs no sweep'; fi
    fi
fi

if want D32; then
    reset D32; lists ""
    if after_sweep 3 'once per sample'; then check 'D32 one sweep per sample' "$(count ticks)" "$(count n)"; fi
fi

if want D33; then
    reset D33
    h=$(c_why 'CI run 9 cancelled at this head after a green run; held: autorun off')
    x=$(c_why 'CI run 9 cancelled x2 at this head after a green run')
    lists "$h" "$h" "$h" "$h" "$x" "$x"; aged ci-masked 14@1234567 held
    woke 1 'held: autorun off'
    contains 'D33 the held line wakes' "$OUT" "$NEW_C"
    quiet 3 'held: a second run'
    lists "$h" "$h" "$h" "$x" "$x"
    woke 5 'cancelled x2 after held'
    contains 'D33 the hand rerun cancelled again wakes' "$OUT" "$NEW_C"
fi

if want D34; then
    R=D34
    for phrase in 'rerun sent' 'reserved by another sweep' 'held: ' 'judge-pending:' 'hold="drain '; do
        if grep -qF -e "$phrase" "$SWEEP"; then pass "D34 the sweep prints: $phrase"; else fail "D34 the sweep no longer prints: $phrase"; fi
    done
fi

if want D35; then
    reset D35
    many=""
    i=0
    while [ "$i" -lt 120 ]; do
        i=$((i + 1))
        many="${many}DUTY owed-stale o$i :: x :: next: x
"
    done
    lists "$C
${many%?}"
    if after_sweep 1 'over 100 owed-stale'; then
        check 'D35 one owed-stale line' 'DUTY owed-stale x120 (not listed; run the sweep by hand)' "$(printf '%s\n' "$OUT" | grep '^DUTY owed-stale ')"
        contains 'D35 the other kind is carried in full' "$OUT" "$C"
        check 'D35 no folded id is marked shown' 0 "$(state | awk '$1 == "owed-stale" && $6 != 0' | grep -c .)"
        check 'D35 every folded id keeps its state line' 120 "$(state | awk '$1 == "owed-stale"' | grep -c .)"
        check 'D35 the carried id is marked shown' 1 "$(state | awk '$1 == "ci-masked" { print $6 }')"
    fi
fi

if want D36; then
    reset D36
    g='DUTY guard-refusal guard=block-x rule=rule-1 instance=main :: x :: next: x'
    lists "$g" ""
    woke 1 'a once-printed guard-refusal'
    contains 'D36 the first list wakes' "$OUT" 'WAKE chief-duty 1 new=guard-refusal:guard=block-x:rule=rule-1:instance=main'
    contains 'D36 the wake carries the line' "$OUT" "$g"
    quiet 2 'the line is gone'
fi

if want D37; then
    reset D37
    g1='DUTY guard-refusal guard=block-x rule=rule-1 instance=main :: x :: next: x'
    g2='DUTY guard-refusal guard=block-x rule=rule-2 instance=main :: x :: next: x'
    lists "$g1" "$g2" ""
    woke 1 'the first class of a guard'
    woke 2 'a second class of the same guard'
    contains 'D37 the second class wakes with its own id' "$OUT" 'WAKE chief-duty 1 new=guard-refusal:guard=block-x:rule=rule-2:instance=main'
    check 'D37 both classes keep their own state line, marked shown' 2 "$(state | awk 'NF == 6 && $1 == "guard-refusal" && $6 == 1' | grep -c .)"
    quiet 3 'both lines are gone'
fi

DSP='DUTY dispatch-owed '"${KP}"'-1 :: x :: next: x'
if want D38; then
    reset D38; lists "$C
$DSP"
    if after_sweep 1 'first wake'; then
        contains 'D38 the first wake prints the row' "$OUT" "$C"
        contains 'D38 the first wake prints the other row' "$OUT" "$DSP"
    fi
    if after_sweep 2 'a repeat wake, no change'; then
        lacks 'D38 the repeat wake prints no row' "$OUT" "$C"
        lacks 'D38 the repeat wake prints no other row' "$OUT" "$DSP"
        contains 'D38 the repeat wake prints the summary line' "$OUT" "chief-duty: 2 duty rows unchanged, see $inbox.wait.duty"
    fi
fi

if want D39; then
    reset D39; c2=$(c_why 'CI run 9 failed, now another why text')
    lists "$C
$DSP" "$c2
$DSP"
    after_sweep 1 'first wake'
    if after_sweep 2 'a changed row'; then
        contains 'D39 the changed row is printed' "$OUT" "$c2"
        lacks 'D39 the unchanged row is not' "$OUT" "$DSP"
        contains 'D39 the unchanged row is counted' "$OUT" 'chief-duty: 1 duty rows unchanged, see '
    fi
fi

if want D40; then
    reset D40
    lists 'DUTY resume-unowned '"${KP}"'-7 /h/N7-RESUME.md 2d :: x :: next: x' 'DUTY resume-unowned '"${KP}"'-7 /h/N7-RESUME.md 3d :: x :: next: x'
    after_sweep 1 'first wake'
    if after_sweep 2 'only the age moved'; then
        lacks 'D40 an age-only change is not a change' "$OUT" 'DUTY resume-unowned '"${KP}"'-7'
        contains 'D40 the row is counted unchanged' "$OUT" 'chief-duty: 1 duty rows unchanged, see '
    fi
fi

if want D41; then
    reset D41
    many=""; i=0
    while [ "$i" -lt 40 ]; do
        i=$((i + 1))
        many="${many}DUTY dispatch-owed HIMMEL-$((100 + i)) :: operator-directed To Do ticket, the dispatcher says listed LOCAL :: next: x
"
    done
    lists "${many%?}"
    export CHIEF_WAIT_WAKE_CAP=2048
    if after_sweep 1 'a wake over the cap'; then
        contains 'D41 the pointer line names the file and the cap' "$OUT" "more duty rows over the 2048-byte wake cap, see $inbox.wait.duty"
        carried=$(printf '%s\n' "$OUT" | sed -n '/^chief-duty [0-9]* as of /,/^chief-duty: /p' | wc -c)
        if [ "$carried" -le 2048 ]; then pass "D41 the carried block stays under the cap ($carried bytes)"; else fail "D41 the carried block is $carried bytes, over 2048"; fi
        contains 'D41 the first row still prints' "$OUT" 'DUTY dispatch-owed '"${KP}"'-101 '
        lacks 'D41 the last row is behind the pointer' "$OUT" 'DUTY dispatch-owed '"${KP}"'-140 '
    fi
    if after_sweep 2 'the next wake'; then
        contains 'D41 rows behind the pointer count as shown' "$OUT" 'chief-duty: 40 duty rows unchanged, see '
        lacks 'D41 no pointer on the next wake' "$OUT" 'over the 2048-byte wake cap'
    fi
    unset CHIEF_WAIT_WAKE_CAP
fi

if want D42; then
    R=D42
    rc=0; out=$(DUTY_PART=z bash "$HERE/test-chief-wait-duty.sh" 2>&1) || rc=$?
    check 'D42 an unknown DUTY_PART exits 2' 2 "$rc"
    contains 'D42 the message names the allowed values' "$out" 'DUTY_PART must be a, b or all'
fi

HB_OLD='0985760999270180a28128fdadce8bf4cdebe88f'
HB_NEW='b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6'
STUB_GH="$STUB/gh.sh"
printf '#!/usr/bin/env bash\ncase "$*" in *"pr list"*) cat "$WORK/prs.json" ;; esac\n' > "$STUB_GH"
chmod +x "$STUB_GH"
hb_reset() {
    reset "$1"
    rm -rf "$WORK/verdicts" "$WORK/mirror" "$WORK/state" "$WORK/prs.json" "$WORK"/N*.md
    mkdir -p "$WORK/verdicts" "$WORK/mirror" "$WORK/state"
    printf '# chief\n\n## Live state\nqueue: %s\n' "$2" > "$chief"
    printf -- '---\nkey: "%s-11773"\npriority: "High"\n---\n' "$KP" > "$WORK/mirror/${KP}-11773.md"
    printf -- '---\nkey: "%s-9000"\npriority: "Medium"\n---\n' "$KP" > "$WORK/mirror/${KP}-9000.md"
    printf '## Results\n- 05:00 LIVE — building\n' > "$WORK/N11826-${KP}-11826-fix-2026-11-29.md"
    printf '{"workers":[{"label":"N11826","doc":"%s","lane":"native"}]}\n' "$WORK/N11826-${KP}-11826-fix-2026-11-29.md" > "$manifest"
    printf '[{"number":6367,"headRefName":"fix/'"$kp"'-11826-uninstall-home","headRefOid":"%s"}]\n' "$HB_OLD" > "$WORK/prs.json"
    export CHIEF_WAIT_GH="$STUB_GH" HIMMEL_JIRA_MIRROR="$WORK/mirror" TICK_STATE_DIR="$WORK/state" CHIEF_WAIT_HELDBLK_SAMPLE_MIN=0 CHIEF_WAIT_HELDBLK_MIN=30
}
hb_verdict() {
    mkdir -p "$WORK/verdicts/$1"
    printf '# VERDICT %s - judge\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$1" "$2" "$3" "${5:-6367}" > "$WORK/verdicts/$1/judge.md"
    touch -d "$4 minutes ago" "$WORK/verdicts/$1/judge.md"
}
HB_Q1='#6336 '"$KP"'-11773 HELD waits on 11826 wake=done:'"$KP"'-11826 resume=/h/N1-RESUME.md'

if want HB1; then
    hb_reset HB1 "$HB_Q1"; hb_verdict FTj6367a NO-GO "$HB_OLD" 120
    lists ""
    woke 1 'a held row whose blocker holds a NO-GO at its head'
    contains 'HB1 the wake names the held row and its blocker' "$OUT" 'WAKE held-blocker-stuck #6336/'"$KP"'-11773 #6367/'"$KP"'-11826 '
    contains 'HB1 the wake names the reason' "$OUT" 'judge NO-GO'
    check 'HB1 exactly one such line' 1 "$(printf '%s\n' "$OUT" | grep -c '^WAKE held-blocker-stuck ')"
    contains 'HB1 the tick line follows' "$OUT" 'TICK 03:00'
fi

if want HB2; then
    hb_reset HB2 "$HB_Q1"; hb_verdict FTj6367a NO-GO "$HB_OLD" 120
    printf '[{"number":6367,"headRefName":"fix/'"$kp"'-11826-uninstall-home","headRefOid":"%s"}]\n' "$HB_NEW" > "$WORK/prs.json"
    lists ""
    after_sweep 1 'a push newer than the NO-GO'
    lacks 'HB2 a blocker pushed after its NO-GO wakes nothing' "$OUT" 'WAKE held-blocker-stuck'
fi

if want HB3; then
    hb_reset HB3 "$HB_Q1"; hb_verdict FTj6367a NO-GO "$HB_OLD" 5
    lists ""
    after_sweep 1 'a NO-GO five minutes old'
    lacks 'HB3 a NO-GO younger than 30 min wakes nothing' "$OUT" 'WAKE held-blocker-stuck'
fi

if want HB4; then
    hb_reset HB4 "$HB_Q1"; hb_verdict FTj6367a NO-GO "$HB_OLD" 120
    lists ""
    woke 1 'the first sight'
    contains 'HB4 the first sight wakes' "$OUT" 'WAKE held-blocker-stuck'
    after_sweep 2 'the same stuck state again'
    lacks 'HB4 the same stuck state wakes once' "$OUT" 'WAKE held-blocker-stuck'
fi

if want HB5; then
    hb_reset HB5 "#7000 ${KP}-9000 HELD wake=pr:6368 resume=/h/N2-RESUME.md | $HB_Q1"
    printf '[{"number":6367,"headRefName":"fix/'"$kp"'-11826-uninstall-home","headRefOid":"%s"},{"number":6368,"headRefName":"fix/'"$kp"'-9001-x","headRefOid":"%s"}]\n' "$HB_OLD" "$HB_NEW" > "$WORK/prs.json"
    hb_verdict FTj6367a NO-GO "$HB_OLD" 120
    mkdir -p "$WORK/verdicts/FTj6368a"
    printf '## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 6368\n' "$HB_NEW" > "$WORK/verdicts/FTj6368a/judge.md"
    touch -d '120 minutes ago' "$WORK/verdicts/FTj6368a/judge.md"
    printf '## Results\n- 05:00 LIVE — building\n' > "$WORK/N9001-${KP}-9001-x-2026-11-29.md"
    printf '{"workers":[{"label":"N11826","doc":"%s","lane":"native"},{"label":"N9001","doc":"%s","lane":"native"}]}\n' "$WORK/N11826-${KP}-11826-fix-2026-11-29.md" "$WORK/N9001-${KP}-9001-x-2026-11-29.md" > "$manifest"
    lists ""
    woke 1 'two held rows, the High one second in the doc'
    check 'HB5 two lines, High held row first' '#6336/'"$KP"'-11773' "$(printf '%s\n' "$OUT" | grep '^WAKE held-blocker-stuck ' | sed -n '1s/^WAKE held-blocker-stuck \([^ ]*\) .*/\1/p')"
    check 'HB5 the Medium row second' '#7000/'"$KP"'-9000' "$(printf '%s\n' "$OUT" | grep '^WAKE held-blocker-stuck ' | sed -n '2s/^WAKE held-blocker-stuck \([^ ]*\) .*/\1/p')"
fi

if want HB6; then
    hb_reset HB6 "$HB_Q1"
    printf '[{"name":"CI","event":"pull_request","head_sha":"%s","status":"completed","conclusion":"failure","created_at":"%s"}]\n' "$HB_OLD" "$(date -u -d '3 hours ago' +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/state/tick-ciguard-runs.json"
    lists ""
    woke 1 'a blocker whose CI is red at its head'
    contains 'HB6 the reason is the red CI' "$OUT" 'WAKE held-blocker-stuck #6336/'"$KP"'-11773 #6367/'"$KP"'-11826 CI red'
fi

if want HB7; then
    hb_reset HB7 "$HB_Q1"
    printf '{"workers":[]}\n' > "$manifest"
    printf '%s %s\n' "#6336/${KP}-11773|#6367/${KP}-11826|no live owner@$HB_OLD" "$(( $(date +%s) - 7200 ))" > "$inbox.wait.heldblk-seen"
    lists ""
    woke 1 'a blocker with no live owner for two hours'
    contains 'HB7 the reason is the missing owner' "$OUT" 'WAKE held-blocker-stuck #6336/'"$KP"'-11773 #6367/'"$KP"'-11826 no live owner'
fi

if want HB8; then
    hb_reset HB8 "$HB_Q1"
    printf '{"workers":[]}\n' > "$manifest"
    lists ""
    after_sweep 1 'a blocker with no owner, first seen now'
    lacks 'HB8 a first sight of a missing owner wakes nothing yet' "$OUT" 'WAKE held-blocker-stuck'
fi

if want HB9; then
    hb_reset HB9 "$HB_Q1"
    printf '[{"number":6367,"headRefName":"fix/'"$kp"'-11826-a","headRefOid":"%s"},{"number":6370,"headRefName":"fix/'"$kp"'-11826-b","headRefOid":"%s"}]\n' "$HB_NEW" "$HB_OLD" > "$WORK/prs.json"
    hb_verdict FTj6370a NO-GO "$HB_OLD" 120 6370
    lists ""
    woke 1 'a second open PR of the same ticket is the stuck one'
    contains 'HB9 the wake names the stuck one' "$OUT" 'WAKE held-blocker-stuck #6336/'"$KP"'-11773 #6370/'"$KP"'-11826 judge NO-GO'
fi

if want HB10; then
    hb_reset HB10 "$HB_Q1"
    printf '## Results\n- 05:00 WRAPPED — done\n- 05:10 a note after the wrap\n' > "$WORK/N11826-${KP}-11826-fix-2026-11-29.md"
    printf '%s %s\n' "#6336/${KP}-11773|#6367/${KP}-11826|no live owner@$HB_OLD" "$(( $(date +%s) - 7200 ))" > "$inbox.wait.heldblk-seen"
    lists ""
    woke 1 'a note after WRAPPED does not make the worker live'
    contains 'HB10 the reason is the missing owner' "$OUT" 'WAKE held-blocker-stuck #6336/'"$KP"'-11773 #6367/'"$KP"'-11826 no live owner'
fi

if want HB11; then
    hb_reset HB11 "$HB_Q1"
    printf '[{"name":"CI","event":"pull_request","head_sha":"%s","status":"completed","conclusion":"failure","created_at":"%s","updated_at":"%s"}]\n' "$HB_OLD" "$(date -u -d '3 hours ago' +%Y-%m-%dT%H:%M:%SZ)" "$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/state/tick-ciguard-runs.json"
    lists ""
    after_sweep 1 'a CI run created long ago that failed a minute ago'
    lacks 'HB11 a CI failure under 30 min old wakes nothing' "$OUT" 'WAKE held-blocker-stuck'
fi

if want HB12; then
    hb_reset HB12 "$HB_Q1"
    printf '## Results\n- 05:00 WRAPPED_UP the notes\n' > "$WORK/N11826-${KP}-11826-fix-2026-11-29.md"
    printf '%s %s\n' "#6336/${KP}-11773|#6367/${KP}-11826|no live owner@$HB_OLD" "$(( $(date +%s) - 7200 ))" > "$inbox.wait.heldblk-seen"
    lists ""
    after_sweep 1 'a bullet that only starts with the letters WRAPPED'
    lacks 'HB12 a longer word is no status marker, the worker stays live' "$OUT" 'WAKE held-blocker-stuck'
fi

C2='DUTY ci-masked 15@2345678 :: CI run 10 failed at this head after an earlier green run :: next: x'
C3='DUTY ci-masked 16@3456789 :: CI run 11 failed at this head after an earlier green run :: next: x'
tk_line() {
    local n="$1" w="" t="" a="" i=0
    while [ "$i" -lt "$n" ]; do
        i=$((i + 1)); w="${w}X$i:WRAPPED,"; t="${t}X$i:WRAPPED,"; a="${a}X$i:MERGED#$((6000 + i)),"
    done
    printf 'TICK 03:00 hb=1m workers=%s%s livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=%s%s acts=%s%s inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip\n' "$w" "$2" "$t" "$3" "$a" "$4"
}
tick_bytes() { printf '%s\n' "$OUT" | grep -E '^(TICK |tick: )' | wc -c; }
tick_of() { printf '%s\n' "$OUT" | grep '^TICK ' | head -n 1; }
TK_L='N1:FRESH'; TK_T='N1:LIVE'; TK_A='N1:READY#7'

if want TK1; then
    reset TK1; lists "$C" "$C"; aged ci-masked 14@1234567 -
    tk_line 400 "$TK_L" "$TK_T" "$TK_A" > "$STUB/tick.line"
    base_bytes=$(wc -c < "$STUB/tick.line")
    woke 1 'a wake whose manifest holds 400 closed workers'
    tb=$(tick_bytes)
    if [ "$tb" -le 6144 ]; then pass "TK1 the TICK block is $tb bytes (the full line is $base_bytes), under 6 KB"; else fail "TK1 the TICK block is $tb bytes (the full line is $base_bytes), over 6144"; fi
    tl=$(tick_of)
    if [ "${#tl}" -le 4096 ]; then pass "TK1 the TICK line itself is ${#tl} bytes, within its 4096-byte cap"; else fail "TK1 the TICK line is ${#tl} bytes, over 4096"; fi
    contains 'TK1 the live worker stays in workers=' "$(tick_of)" ' workers=N1:FRESH '
    contains 'TK1 the live worker stays in tails=' "$(tick_of)" ' tails=N1:LIVE '
    contains 'TK1 the live worker stays in acts=' "$(tick_of)" ' acts=N1:READY#7 '
    lacks 'TK1 no closed worker is printed' "$OUT" 'X1:WRAPPED'
    contains 'TK1 the pointer line names the cap, the count and the file' "$OUT" "tick: over the 4096-byte TICK cap, left out 400 closed workers; full line in $inbox.wait.tick"
    check 'TK1 the pointer file holds the full line' 1 "$(grep -c 'X400:MERGED#6400' "$inbox.wait.tick" 2>/dev/null)"
fi

if want TK2; then
    reset TK2; lists "$C" "$C
$C2"; aged ci-masked 14@1234567 -; aged ci-masked 15@2345678 -
    tk_line 400 "$TK_L" "$TK_T" "$TK_A" > "$STUB/tick.line"
    woke 1 'the first wake'
    contains 'TK2 the first wake carries the pointer' "$OUT" 'tick: over the 4096-byte TICK cap, left out 400 closed workers'
    woke 2 'the second wake, the same TICK line'
    lacks 'TK2 the second wake prints no closed worker' "$OUT" 'X1:WRAPPED'
    lacks 'TK2 the second wake has no pointer line' "$OUT" 'left out'
    contains 'TK2 the second wake still carries the live worker' "$(tick_of)" ' workers=N1:FRESH '
    tb=$(tick_bytes)
    if [ "$tb" -le 1024 ]; then pass "TK2 the repeat TICK block is $tb bytes"; else fail "TK2 the repeat TICK block is $tb bytes, over 1024"; fi
fi

if want TK3; then
    reset TK3; lists "$C" "$C
$C2" "$C
$C2
$C3"; aged ci-masked 14@1234567 -; aged ci-masked 15@2345678 -; aged ci-masked 16@3456789 -
    tk_line 0 'N2:FRESH' 'N2:LIVE' 'N2:READY#7' > "$STUB/tick.line"
    woke 1 'N2 is live'
    contains 'TK3 N2 is live in workers=' "$(tick_of)" ' workers=N2:FRESH '
    tk_line 0 'N2:WRAPPED' 'N2:WRAPPED' 'N2:MERGED#7' > "$STUB/tick.line"
    woke 2 'N2 wrapped between wakes'
    contains 'TK3 the wake that sees the wrap shows it once in workers=' "$(tick_of)" ' workers=N2:WRAPPED '
    contains 'TK3 and once in tails=' "$(tick_of)" ' tails=N2:WRAPPED '
    contains 'TK3 and once in acts=' "$(tick_of)" ' acts=N2:MERGED#7 '
    woke 3 'N2 stays wrapped'
    lacks 'TK3 a worker that closed leaves workers=' "$(tick_of)" 'N2:WRAPPED'
    lacks 'TK3 and tails=' "$(tick_of)" 'N2:'
    contains 'TK3 workers= reads none' "$(tick_of)" ' workers=none '
    contains 'TK3 tails= reads none' "$(tick_of)" ' tails=none '
    lacks 'TK3 acts= is dropped, as tick.sh drops acts=none' "$(tick_of)" ' acts='
fi

if want TK4; then
    reset TK4; lists "$C" "$C
$C2"; aged ci-masked 14@1234567 -; aged ci-masked 15@2345678 -
    tk_line 3 "$TK_L" "$TK_T" "$TK_A" > "$STUB/tick.line"
    woke 1 'three closed workers, under the cap'
    contains 'TK4 a TICK under the cap is printed whole' "$(tick_of)" ' workers=X1:WRAPPED,X2:WRAPPED,X3:WRAPPED,N1:FRESH '
    lacks 'TK4 no pointer under the cap' "$OUT" 'left out'
    woke 2 'the same line again'
    contains 'TK4 the live worker is in workers= (negative control)' "$(tick_of)" ' workers=N1:FRESH '
    contains 'TK4 the live worker is in tails= (negative control)' "$(tick_of)" ' tails=N1:LIVE '
    contains 'TK4 the live worker is in acts= (negative control)' "$(tick_of)" ' acts=N1:READY#7 '
    lacks 'TK4 the closed ones, shown once, are gone' "$(tick_of)" 'X1:'
fi

if want TK5; then
    reset TK5; lists "$C"; aged ci-masked 14@1234567 -
    lw=""; lt=""; la=""; i=0
    while [ "$i" -lt 300 ]; do
        i=$((i + 1)); lw="${lw}L$i:FRESH,"; lt="${lt}L$i:LIVE,"; la="${la}L$i:READY#$i,"
    done
    tk_line 0 "${lw%,}" "${lt%,}" "${la%,}" > "$STUB/tick.line"
    woke 1 'a line over the cap with 300 live workers and no closed one'
    tb=$(tick_bytes)
    if [ "$tb" -le 6144 ]; then pass "TK5 the TICK block is $tb bytes, under 6 KB"; else fail "TK5 the TICK block is $tb bytes, over 6144"; fi
    tl=$(tick_of)
    if [ "${#tl}" -le 4096 ]; then pass "TK5 the TICK line itself is ${#tl} bytes, within its 4096-byte cap"; else fail "TK5 the TICK line is ${#tl} bytes, over 4096"; fi
    contains 'TK5 the pointer names the cut fields, largest first' "$OUT" "tick: over the 4096-byte TICK cap, left out fields acts,workers; full line in $inbox.wait.tick"
    lacks 'TK5 no closed workers are claimed' "$OUT" 'closed workers'
    contains 'TK5 a small field stays' "$(tick_of)" ' capacity=ok '
    check 'TK5 the pointer file holds the live rows' 1 "$(grep -c 'L300:READY#300' "$inbox.wait.tick" 2>/dev/null)"
fi

if want TK6; then
    reset TK6; lists "$C" "$C
$C2"; aged ci-masked 15@2345678 -
    tk_line 3 "$TK_L" "$TK_T" "$TK_A" > "$STUB/tick.line"
    after_sweep 1 'a telegram wake that prints no TICK line'
    lacks 'TK6 the telegram wake prints no TICK line' "$OUT" 'TICK 03:00'
    check 'TK6 and marks no closed worker as shown' 0 "$(wc -c < "$inbox.wait.tick-shown" 2>/dev/null || echo 0)"
    woke 2 'the next wake that prints the TICK line'
    contains 'TK6 the closed workers are still shown there' "$(tick_of)" ' workers=X1:WRAPPED,X2:WRAPPED,X3:WRAPPED,N1:FRESH '
fi

if want TK7; then
    reset TK7; lists ""
    tk_line 400 "$TK_L" "$TK_T" "$TK_A" > "$STUB/tick.line"
    after_tick 1 'the first run saves the key'
    tk_line 400 "$TK_L" "$TK_T" "$TK_A" | sed 's/ prs=#10 / prs=#10,#11 /' > "$STUB/tick.line"
    start
    i=0
    while [ "$i" -lt 200 ] && ! { [ "$(count ticks)" -ge 3 ] && ! grep -q 'state=sampling' "$inbox.wait" 2>/dev/null; }; do sleep 0.1; i=$((i + 1)); done
    kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null
    hk=$(cat "$inbox.wait.housekeeping" 2>/dev/null)
    contains 'TK7 the digest holds the changed tick' "$hk" 'tick changed=prs'
    contains 'TK7 the queued line is capped, names what was left out, on one line' "$hk" ' | tick: over the 4096-byte TICK cap, left out 400 closed workers'
    lacks 'TK7 the queued line carries no file pointer' "$hk" 'full line in'
    lacks 'TK7 the queued line carries no closed worker' "$hk" 'X1:WRAPPED'
    check 'TK7 the queue is one line' 1 "$(printf '%s\n' "$hk" | grep -c .)"
    check 'TK7 no snapshot file is written by the digest' absent "$([ -e "$inbox.wait.tick" ] || [ -e "$inbox.wait.tick-digest" ] && echo present || echo absent)"
fi

RT_BASE='TICK 03:00 hb=1m workers=N1:FREE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:? inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip'
rt() { printf '%s%s\n' "$RT_BASE" "${1:+ $1}"; }
export CHIEF_WAIT_STATION="$STUB/off.sh" CHIEF_WAIT_PAGE_CMD="$STUB/off.sh" CHIEF_WAIT_ORPHAN="$STUB/off.sh" HIMMEL_CORE_CHECK_BATCH=off CHIEF_WAIT_REPOOL_TIMEOUT=10
export HOME="$WORK/home"; mkdir -p "$HOME"
export HIMMEL_RELEASE_STATE_DIR="$WORK/no-release-declared" TICK_RMRUN_MIN_SECS=600
mkdir -p "$WORK/stub-jira"
cat > "$WORK/stub-jira/index.js" <<'STUBEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUBEOF
export NEXT_DISPATCH_JIRA_CLI="$WORK/stub-jira/index.js"
rm -rf "$WORK/verdicts" "$WORK/mirror" "$WORK/state" "$WORK/prs.json" "$WORK"/N*.md
printf '{"workers":[]}\n' > "$manifest"
unset CHIEF_WAIT_GH HIMMEL_JIRA_MIRROR TICK_STATE_DIR CHIEF_WAIT_HELDBLK_SAMPLE_MIN CHIEF_WAIT_HELDBLK_MIN
cat > "$STUB/dispatch.sh" <<'EOF'
#!/usr/bin/env bash
case " $* " in
    *" --priority-pool-only "*)
        printf '# pool=0/7,LOW\nPOOL-EMPTY\n'
        [ ! -f "$WORK/pool.disp" ] || cat "$WORK/pool.disp" ;;
esac
EOF
pool_on() { export CHIEF_WAIT_DISPATCH="$STUB/dispatch.sh" CHIEF_WAIT_UNDERFILL_REPOOL_SEC="${1:-3600}"; printf '# disposition %s-16 classification BLOCKED: needs slicing\n' "$KP" > "$WORK/pool.disp"; }
pool_off() { export CHIEF_WAIT_DISPATCH="$STUB/off.sh"; unset CHIEF_WAIT_UNDERFILL_REPOOL_SEC; rm -f "$WORK/pool.disp"; }
settle() {
    local i=0
    while [ "$i" -lt 300 ]; do
        if [ "$(count n)" -ge "${1:-1}" ] && ! grep -q 'state=sampling' "$inbox.wait" 2>/dev/null; then return 0; fi
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
tick_wait() {
    local i=0
    while [ "$i" -lt 300 ]; do
        kill -0 "$wp" 2>/dev/null || return 1
        if [ "$(count ticks)" -ge "$1" ] && ! grep -q 'state=sampling' "$inbox.wait" 2>/dev/null; then return 0; fi
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
alive() { if kill -0 "$wp" 2>/dev/null; then echo yes; else echo no; fi; }
stop() { kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null; OUT=$(cat "$WORK/out"); }
hk() { cat "$inbox.wait.housekeeping" 2>/dev/null; }
present() { if [ -e "$1" ]; then echo present; else echo absent; fi; }
nonempty() { if [ -s "$1" ]; then echo present; else echo absent; fi; }
line_of() { printf '%s\n' "$OUT" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }
in_order() {
    local a b c
    a="$(line_of "$2")"; b="$(line_of "$3")"; c="$(line_of "$4")"
    if [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]; then pass "$1: the block order holds"; else fail "$1: order '$2' < '$3' < '$4' ($a $b $c) in: $OUT"; fi
}

ride_alone() {
    reset "$1"; lists ""; printf '%s\n' "$2" > "$STUB/tick.line"
    start; settle || fail "$1: the first pass did not end"
    check "$1: no exit within the sample" yes "$(alive)"
    contains "$1: the line is in the buffer" "$(hk)" "$3"
    stop
    lacks "$1: no WAKE $4 line" "$OUT" "WAKE $4"
}
ride_carry() {
    reset "$1"; lists "$C"; printf '%s\n' "$2" > "$STUB/tick.line"
    start; settle || fail "$1: the first pass did not end"
    printf 'telegram line\n' >> "$inbox"
    if ! finish 100; then fail "$1: no wake after the telegram line"; return 1; fi
    contains "$1: the telegram wake" "$OUT" 'WAKE telegram'
    in_order "$1" "$C" 'look-only since last wake:' "$3"
    check "$1: the buffer is gone" absent "$(present "$inbox.wait.housekeeping")"
    check "$1: .since is gone" absent "$(present "$inbox.wait.housekeeping.since")"
    start; settle 2 || fail "$1: the second pass did not end"
    printf 'telegram line two\n' >> "$inbox"
    finish 100 || fail "$1: no second wake"
    lacks "$1: a second telegram wake prints no ride line" "$OUT" "$3"
}
real_wake() {
    reset "$1"; lists ""; printf '%s\n' "$2" > "$STUB/tick.line"
    start
    if finish 150; then contains "$1 exits on its sample" "$OUT" "$3"; else fail "$1: no wake within 15 s"; fi
}
real_wake_after() {
    reset "$1"; lists ""; printf '%s\n' "$2" > "$STUB/tick.line"
    start; tick_wait 1 || fail "$1: the baseline sample did not end"
    printf '%s\n' "$3" > "$STUB/tick.line"
    if finish 150; then contains "$1 exits" "$OUT" "$4"; check "$1 on the expected sample" "$5" "$(count ticks)"; else fail "$1: no wake within 15 s"; fi
}

if want RD1; then
    ride_alone 'RD1 station BEHIND alone does not wake' "$(rt station=BEHIND:3)" 'station BEHIND:3' station
    ride_alone 'RD1 rm-queue alone does not wake' "$(rt rm-queue=1,31m)" 'rm-queue rm-queue=1,31m' rm-queue
    ride_alone 'RD1 doctor alone does not wake' "$(rt doctor=C16-hooks)" 'doctor C16-hooks' doctor
    pool_on
    ride_alone 'RD1 pool-unresolved at capacity=ok alone does not wake' "$(rt)" 'pool-unresolved capacity=ok' pool-unresolved
    pool_off
    reset 'RD1 a look-only tick change writes no .since and does not flush'; lists ""
    export HOUSEKEEPING_DIGEST_SECS=2
    rt > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD1 look-only: the baseline sample did not end'
    rt | sed 's/tails=N1:?/tails=N1:ACK/' > "$STUB/tick.line"
    tick_wait 3 || true
    sleep 6
    check 'RD1 a look-only tick: no exit within 6 s of the queue' yes "$(alive)"
    contains 'RD1 a look-only tick: the line is queued' "$(hk)" 'tick changed=tails'
    check 'RD1 a look-only tick: no .since' absent "$(present "$inbox.wait.housekeeping.since")"
    stop
    lacks 'RD1 a look-only tick: no WAKE housekeeping' "$OUT" 'WAKE housekeeping'
    unset HOUSEKEEPING_DIGEST_SECS
    reset 'RD1 with an unwritable buffer a station line wakes at once'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    mkdir "$inbox.wait.housekeeping"
    start
    if finish 150; then contains 'RD1 an unwritable buffer: the station wake' "$OUT" 'WAKE station BEHIND:3'; else fail 'RD1 an unwritable buffer: no wake'; fi
    rmdir "$inbox.wait.housekeeping"
fi

if want RD2; then
    ride_carry 'RD2 station rides the next Telegram wake' "$(rt station=BEHIND:3)" 'station BEHIND:3'
    ride_carry 'RD2 rm-queue rides the next Telegram wake' "$(rt rm-queue=1,31m)" 'rm-queue rm-queue=1,31m'
    ride_carry 'RD2 doctor rides the next Telegram wake' "$(rt doctor=C16-hooks)" 'doctor C16-hooks'
    pool_on
    ride_carry 'RD2 pool-unresolved at capacity=ok rides the next Telegram wake' "$(rt)" 'pool-unresolved capacity=ok'
    pool_off
fi

if want RD10; then
    pool_on
    reset 'RD10 a pool block that wakes drops the queued capacity=ok line'; lists ""
    printf 'pool-unresolved capacity=ok pool=1/0/0/1 queued-before\n' > "$inbox.wait.housekeeping"
    printf 'seen\n' > "$inbox.wait.poolhk"
    contains 'RD10 setup: the queued line is in the buffer' "$(hk)" 'queued-before'
    check 'RD10 setup: the poolhk marker is seeded' present "$(present "$inbox.wait.poolhk")"
    rt | sed 's/capacity=ok/capacity=UNDERFILLED:1/' > "$STUB/tick.line"
    start
    if finish 150; then
        contains 'RD10 the pool block wakes' "$OUT" 'WAKE pool-unresolved capacity=UNDERFILLED:1'
        lacks 'RD10 the queued capacity=ok line is not carried beside it' "$OUT" 'queued-before'
    else fail 'RD10 no pool wake'; fi
    pool_off
fi

if want RD3; then
    reset 'RD3 a Telegram line'; lists ""; rt > "$STUB/tick.line"
    start; settle || fail 'RD3 telegram: the first pass did not end'
    printf 'telegram line\n' >> "$inbox"
    if finish 100; then contains 'RD3 a Telegram line exits on its sample' "$OUT" 'WAKE telegram'; else fail 'RD3 no telegram wake'; fi
    reset 'RD3 WAKE chief-duty'; lists "$C" "$C"; rt > "$STUB/tick.line"
    woke 2 'a new owed duty'
    contains 'RD3 WAKE chief-duty exits on its sample' "$OUT" "$NEW_C"
    real_wake 'RD3 a repair row' "$(rt repair=off:unread)" 'WAKE repair off:unread'
    real_wake 'RD3 a mon-down row' "$(rt mon-down=1234)" 'WAKE mon '
    pool_on
    real_wake 'RD3 an UNDERFILLED:1 pool block' "$(rt | sed 's/capacity=ok/capacity=UNDERFILLED:1/')" 'WAKE pool-unresolved capacity=UNDERFILLED:1'
    real_wake 'RD3 a capacity=unknown pool block' "$(rt | sed 's/capacity=ok/capacity=unknown/')" 'WAKE pool-unresolved capacity=unknown'
    reset 'RD3 a failed sample pool block'; lists ""; rt > "$STUB/tick.line"; printf '1\n' > "$WORK/tickrc"
    start
    if finish 150; then contains 'RD3 a failed sample pool block exits on its sample' "$OUT" 'WAKE pool-unresolved capacity=?'; else fail 'RD3 a failed sample: no wake'; fi
    pool_off
    real_wake_after 'RD3 a FINDING token' "$(rt)" "$(rt | sed 's/tails=N1:?/tails=N1:FINDING/')" 'WAKE tick changed=tails' 2
    real_wake_after 'RD3 a BLOCKED worker event' "$(rt)" "$(rt | sed 's/tails=N1:?/tails=N1:BLOCKED/')" 'WAKE tick changed=tails' 2
    real_wake_after 'RD3 a denials change wakes on the second changed sample' "$(rt)" "$(rt | sed 's/denials=none/denials=N1:1/')" 'WAKE tick changed=denials' 3
    real_wake_after 'RD3 RESOLVED with denials wakes on the first sample' "$(rt)" "$(rt | sed 's/denials=none/denials=N1:1/;s/tails=N1:?/tails=N1:RESOLVED/')" 'WAKE tick changed=' 2
    reset 'RD3 station and repair on one tick'; lists ""; rt 'station=BEHIND:3 repair=off:unread' > "$STUB/tick.line"
    start
    if finish 150; then
        check 'RD3 station and repair on one tick exit repair' 'WAKE repair' "$(printf '%s\n' "$OUT" | head -n 1 | cut -c1-11)"
        in_order 'RD3 station and repair on one tick' 'WAKE repair' 'look-only since last wake:' 'station BEHIND:3'
    else fail 'RD3 station and repair: no wake'; fi
fi

if want RD4; then
    export HOUSEKEEPING_DIGEST_SECS=0
    real_wake 'RD4 digest 0 keeps the station wake' "$(rt station=BEHIND:3)" 'WAKE station BEHIND:3'
    real_wake 'RD4 digest 0 keeps the rm-queue wake' "$(rt rm-queue=1,31m)" 'WAKE rm-queue rm-queue=1,31m'
    real_wake 'RD4 digest 0 keeps the doctor wake' "$(rt doctor=C16-hooks)" 'WAKE doctor C16-hooks'
    pool_on
    real_wake 'RD4 digest 0 keeps the pool-unresolved wake' "$(rt)" 'WAKE pool-unresolved capacity=ok'
    pool_off
    real_wake_after 'RD4 digest 0 keeps the tick wake' "$(rt)" "$(rt | sed 's/tails=N1:?/tails=N1:ACK/')" 'WAKE tick changed=tails' 3
    unset HOUSEKEEPING_DIGEST_SECS
fi

if want RD5; then
    reset 'RD5 a new station value replaces the old line'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD5 replace: no baseline sample'
    contains 'RD5 replace: the first value is queued' "$(hk)" 'station BEHIND:3'
    rt station=BEHIND:4 > "$STUB/tick.line"; tick_wait 2 || fail 'RD5 replace: no second sample'
    check 'RD5 a new station value replaces the old line' 'station BEHIND:4' "$(hk)"
    stop
    reset 'RD5 a current station drops the line'; lists ""; rt station=BEHIND:4 > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD5 drop: no baseline sample'
    contains 'RD5 drop: the station line is queued first' "$(hk)" 'station BEHIND:4'
    rt > "$STUB/tick.line"; tick_wait 2 || fail 'RD5 drop: no second sample'
    check 'RD5 a current station drops the line' absent "$(nonempty "$inbox.wait.housekeeping")"
    stop
    reset 'RD5 a current station drops the line when the same tick exits on repair'; lists ""; rt station=BEHIND:4 > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD5 repair: no baseline sample'
    contains 'RD5 repair: the station line is queued first' "$(hk)" 'station BEHIND:4'
    rt repair=off:unread > "$STUB/tick.line"
    if finish 150; then
        contains 'RD5 repair: the sample exits repair' "$OUT" 'WAKE repair off:unread'
        lacks 'RD5 a current station drops the line when the same tick exits on repair' "$OUT" 'station BEHIND'
    else fail 'RD5 repair: no wake'; fi
    pool_on 1
    reset 'RD5 a resolved pool drops the line'; lists ""; rt > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD5 pool: no baseline sample'
    contains 'RD5 pool: the pool line is queued first' "$(hk)" 'pool-unresolved capacity=ok'
    : > "$WORK/pool.disp"
    i=0; while [ "$i" -lt 100 ] && [ -n "$(hk)" ]; do sleep 0.1; i=$((i + 1)); done
    check 'RD5 a resolved pool drops the line' absent "$(nonempty "$inbox.wait.housekeeping")"
    stop
    pool_off
    reset 'RD5 a doctor id that left is not carried'; lists ""; rt doctor=C16-hooks,C35-other > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD5 doctor: no baseline sample'
    contains 'RD5 doctor: the two ids are queued first' "$(hk)" 'doctor C16-hooks,C35-other'
    rt doctor=C35-other > "$STUB/tick.line"; tick_wait 2 || fail 'RD5 doctor: no second sample'
    printf 'telegram line\n' >> "$inbox"
    if finish 100; then
        contains 'RD5 a doctor id still there is carried' "$OUT" 'doctor C35-other'
        lacks 'RD5 a doctor id that left is not carried' "$OUT" 'C16-hooks'
    else fail 'RD5 doctor: no wake'; fi
    reset 'RD5 a doctor id that left is not flushed by the 900 s window'; lists ""
    printf 'quota-back k ref caller=x\ndoctor C16-hooks,C35-other\n' > "$inbox.wait.housekeeping"
    printf '%s\n' "$(( $(date +%s) - 901 ))" > "$inbox.wait.housekeeping.since"
    printf 'C35-other\n' > "$inbox.wait.doctor"
    rt doctor=C35-other > "$STUB/tick.line"
    start
    if finish 150; then
        contains 'RD5 the window flush prints the other line' "$OUT" 'quota-back k ref caller=x'
        contains 'RD5 the window flush prints the id still there' "$OUT" 'doctor C35-other'
        lacks 'RD5 a doctor id that left is not flushed by the window' "$OUT" 'C16-hooks'
    else fail 'RD5 the window flush: no wake'; fi
    reset 'RD5 a doctor id that left is not flushed at the arm end'; lists ""
    printf 'doctor C16-hooks,C35-other\n' > "$inbox.wait.housekeeping"
    printf 'C35-other\n' > "$inbox.wait.doctor"
    rt doctor=C35-other > "$STUB/tick.line"
    export CHIEF_WAIT_ARM_SEC=603
    start
    if finish 150; then
        contains 'RD5 the arm-end flush prints the id still there' "$OUT" 'doctor C35-other'
        lacks 'RD5 a doctor id that left is not flushed at the arm end' "$OUT" 'C16-hooks'
    else fail 'RD5 the arm-end flush: no wake'; fi
    unset CHIEF_WAIT_ARM_SEC
fi

if want RD6; then
    export CHIEF_WAIT_STREAM_SERVICE=1
    reset 'RD6 board-stale stays queued across a wake'; lists "$C" "$C"; rt > "$STUB/tick.line"
    printf 'board-stale x\n' > "$inbox.wait.housekeeping"; date +%s > "$inbox.wait.housekeeping.since"
    woke 2 'a stream wake'
    contains 'RD6 board-stale stays queued across a wake' "$(hk)" 'board-stale x'
    reset 'RD6 the block order is as at the base'; lists "$C" "$C"; rt > "$STUB/tick.line"
    printf 'tick changed=prs usage=PROCEED\n' > "$inbox.wait.housekeeping"; date +%s > "$inbox.wait.housekeeping.since"
    woke 2 'a stream wake'
    in_order 'RD6 the block order is as at the base' "$C" 'look-only since last wake:' 'tick changed=prs'
    reset 'RD6 no arm-end flush'; lists ""; rt > "$STUB/tick.line"
    printf 'board-stale x\n' > "$inbox.wait.housekeeping"
    export CHIEF_WAIT_ARM_SEC=603
    start; sleep 8
    check 'RD6 no arm-end flush: the waiter is still waiting' yes "$(alive)"
    stop
    lacks 'RD6 no arm-end flush' "$OUT" 'WAKE housekeeping'
    unset CHIEF_WAIT_ARM_SEC
    reset 'RD6 an underfilled pool line stays after poolhk goes'; lists ""; rt > "$STUB/tick.line"
    printf 'pool-unresolved capacity=UNDERFILLED:1 pool=0/7 x\n' > "$inbox.wait.housekeeping"; date +%s > "$inbox.wait.housekeeping.since"
    start; tick_wait 2 || fail 'RD6 an underfilled pool line: the second sample did not end'
    check 'RD6 an underfilled pool line: the waiter is still waiting' yes "$(alive)"
    contains 'RD6 under the stream service an underfilled pool line stays with no poolhk marker' "$(hk)" 'pool-unresolved capacity=UNDERFILLED:1'
    stop
    unset CHIEF_WAIT_STREAM_SERVICE
fi

if want RD7; then
    export HOUSEKEEPING_DIGEST_SECS=2
    reset 'RD7 a ride line writes no .since and no flush follows'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD7 ride: no baseline sample'
    sleep 5
    check 'RD7 a ride line: no exit' yes "$(alive)"
    check 'RD7 a ride line writes no .since' absent "$(present "$inbox.wait.housekeeping.since")"
    stop
    lacks 'RD7 a ride line: no flush follows' "$OUT" 'WAKE housekeeping'
    unset HOUSEKEEPING_DIGEST_SECS
    reset 'RD7 an unowned-prs line writes .since at its own queue time'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    start; tick_wait 1 || fail 'RD7 unowned: no baseline sample'
    check 'RD7 the station line wrote no .since' absent "$(present "$inbox.wait.housekeeping.since")"
    t0=$(date +%s)
    rt 'station=BEHIND:3 unowned-prs=#2575:12m' > "$STUB/tick.line"; tick_wait 2 || fail 'RD7 unowned: no second sample'
    contains 'RD7 the unowned-prs line is queued on top of the station line' "$(hk)" 'unowned-prs #2575:12m'
    contains 'RD7 the station line is still queued' "$(hk)" 'station BEHIND:3'
    since="$(cat "$inbox.wait.housekeeping.since" 2>/dev/null || echo 0)"
    if [ "$since" -ge "$t0" ] && [ "$since" -le "$((t0 + 3))" ]; then pass 'RD7 .since is the unowned-prs queue time'; else fail "RD7 .since $since is not within 3 s of $t0"; fi
    stop
    pool_on 1
    reset 'RD7 an underfilled repeat then capacity=ok leaves no .since'; lists ""; rt > "$STUB/tick.line"
    printf 'pool-unresolved capacity=UNDERFILLED:1 pool=0/7 x\n' > "$inbox.wait.housekeeping"; date +%s > "$inbox.wait.housekeeping.since"
    start; tick_wait 1 || fail 'RD7 pool: no baseline sample'
    check 'RD7 the ok line replaces the underfilled one' 1 "$(grep -c '^pool-unresolved' "$inbox.wait.housekeeping" 2>/dev/null)"
    contains 'RD7 the line left is the capacity=ok one' "$(hk)" 'pool-unresolved capacity=ok'
    check 'RD7 an underfilled repeat then capacity=ok leaves no .since' absent "$(present "$inbox.wait.housekeeping.since")"
    stop
    pool_off
    pool_on 1
    reset 'RD7 an unchanged capacity=ok repeat after a carry writes no .since'; lists "$C"; rt > "$STUB/tick.line"
    start; settle || fail 'RD7 repeat: no first pass'
    printf 'telegram line\n' >> "$inbox"
    finish 100 || fail 'RD7 repeat: no carry wake'
    check 'RD7 the carry emptied the buffer' absent "$(nonempty "$inbox.wait.housekeeping")"
    sleep 1
    start; i=0; while [ "$i" -lt 100 ] && [ -z "$(hk)" ]; do sleep 0.1; i=$((i + 1)); done
    contains 'RD7 the unchanged repeat is queued again' "$(hk)" 'pool-unresolved capacity=ok'
    check 'RD7 an unchanged capacity=ok repeat after a carry writes no .since' absent "$(present "$inbox.wait.housekeeping.since")"
    stop
    pool_off
    reset 'RD7 quota-back does not flush with .since 880 s old'; lists ""; rt > "$STUB/tick.line"
    printf 'quota-back k ref caller=x\n' > "$inbox.wait.housekeeping"; printf '%s\n' "$(( $(date +%s) - 880 ))" > "$inbox.wait.housekeeping.since"
    start; sleep 6
    check 'RD7 quota-back at 880 s: no flush within 6 s' yes "$(alive)"
    stop
    lacks 'RD7 quota-back at 880 s: no WAKE housekeeping' "$OUT" 'WAKE housekeeping'
    reset 'RD7 quota-back flushes with .since 901 s old'; lists ""; rt > "$STUB/tick.line"
    printf 'quota-back k ref caller=x\n' > "$inbox.wait.housekeeping"; printf '%s\n' "$(( $(date +%s) - 901 ))" > "$inbox.wait.housekeeping.since"
    start
    if finish 150; then contains 'RD7 quota-back at 901 s flushes' "$OUT" 'WAKE housekeeping kinds=quota-back'; else fail 'RD7 quota-back at 901 s: no flush'; fi
    reset 'RD7 a Telegram wake inside the window carries quota-back'; lists ""; rt > "$STUB/tick.line"
    printf 'quota-back k ref caller=x\n' > "$inbox.wait.housekeeping"; printf '%s\n' "$(( $(date +%s) - 100 ))" > "$inbox.wait.housekeeping.since"
    start; settle || fail 'RD7 carry: no first pass'
    printf 'telegram line\n' >> "$inbox"
    if finish 100; then contains 'RD7 a Telegram wake inside the window carries quota-back' "$OUT" 'quota-back k ref caller=x'; else fail 'RD7 carry: no wake'; fi
fi

if want RD8; then
    reset 'RD8 the arm-end flush prints once'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    export CHIEF_WAIT_ARM_SEC=603
    start
    if finish 150; then
        contains 'RD8 the arm-end flush' "$OUT" 'WAKE housekeeping at=arm-end kinds=station'
        contains 'RD8 the arm-end flush prints the line' "$OUT" 'station BEHIND:3'
        check 'RD8 the buffer is gone' absent "$(nonempty "$inbox.wait.housekeeping")"
        check 'RD8 .since is gone' absent "$(present "$inbox.wait.housekeeping.since")"
        unset CHIEF_WAIT_ARM_SEC
        start; settle 2 || fail 'RD8 no second pass'
        printf 'telegram line\n' >> "$inbox"
        finish 100 || fail 'RD8 no telegram wake'
        lacks 'RD8 a following Telegram wake prints no ride line' "$OUT" 'station BEHIND:3'
    else fail 'RD8 no arm-end flush within 15 s'; fi
    unset CHIEF_WAIT_ARM_SEC
    reset 'RD8 no flush with CHIEF_WAIT_ARM_SEC unset'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    start; sleep 6
    check 'RD8 unset: no flush within 6 s' yes "$(alive)"
    stop
    reset 'RD8 no flush with CHIEF_WAIT_ARM_SEC=600'; lists ""; rt station=BEHIND:3 > "$STUB/tick.line"
    CHIEF_WAIT_ARM_SEC=600 start; sleep 6
    check 'RD8 600: no flush within 6 s' yes "$(alive)"
    stop
fi

if want RD9; then
    cat > "$WORK/arm.py" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
for node in tree.body:
    if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Tuple):
        names = [n.id for n in node.targets[0].elts]
        if 'BASH_ARM_SEC' in names:
            print(ast.literal_eval(node.value)[names.index('BASH_ARM_SEC')])
PY
    arm_default="$(sed -n 's/^arm_default=\([0-9][0-9]*\).*/\1/p' "$WAIT" | head -n 1)"
    arm_py="$(python3 -I "$WORK/arm.py" "$HERE/chief-wait-stream.py")"
    arm_ms="$(grep -o 'timeout: [0-9]*' "$HERE/../../../docs/handover/chief-sections/waiter.md" | head -n 1 | sed 's/timeout: //')"
    check 'RD9 the arm length has one value: the default is the stream supervisor arm' "$arm_py" "$arm_default"
    check 'RD9 the arm length has one value: the default is the waiter.md timeout' "$arm_ms" "$((${arm_default:-0} * 1000))"
fi

cat > "$STUB/pl.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WORK/pl-args"
[ ! -e /proc/self/fd/9 ] || : > "$WORK/pl-fd9"
printf '%s\n' "$$" > "$WORK/pl-pid"
: > "$WORK/pl-ready"
i=0; while [ ! -e "$WORK/pl-release" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
EOF
PW="DUTY proof-wake $KP-9101 o4 :: woken proof rows, launched by proof-launch.sh :: next: x"
pl_reset() { reset "$1"; : > "$WORK/pl-release"; sleep 0.3; rm -f "$WORK/pl-args" "$WORK/pl-fd9" "$WORK/pl-pid" "$WORK/pl-ready" "$WORK/pl-release"; }
pl_calls() { local i=0; while [ "$i" -lt 100 ] && [ ! -e "$WORK/pl-ready" ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$WORK/pl-ready" ] && wc -l < "$WORK/pl-args" | tr -d ' ' || echo 0; }

if want PL1; then
    pl_reset PL1; lists "$PW"
    CHIEF_WAIT_PROOF_LAUNCH_CMD="$STUB/pl.sh" after_sweep 1 'proof-wake line'
    check '11532-waiter-starts-launcher-detached: one start' 1 "$(pl_calls)"
    contains '11532-waiter-starts-launcher-detached: the bucket, doc and manifest are passed' "$(cat "$WORK/pl-args")" "--bucket $WORK --doc $chief --workers-from $manifest"
    pid="$(cat "$WORK/pl-pid" 2>/dev/null)"
    case "$pid" in ''|*[!0-9]*) fail '11532-waiter-starts-launcher-detached: the launcher published no pid' ;; *) pass '11532-waiter-starts-launcher-detached: the launcher published its pid' ;; esac
    check '11532-waiter-starts-launcher-detached: the waiter exited while the launcher still runs' yes "$(kill -0 "${pid:-0}" 2>/dev/null && echo yes || echo no)"
    check '11532-waiter-starts-launcher-detached: the launcher holds no lock fd 9' no "$([ -e "$WORK/pl-fd9" ] && echo yes || echo no)"
    : > "$WORK/pl-release"
fi

if want PL4; then
    pl_reset PL4; lists "$PW
$C" "$PW
$C"
    CHIEF_WAIT_PROOF_LAUNCH_CMD="$STUB/pl.sh" woke 2 enter
    contains '11532-proof-wake-no-duty-wake: the control duty line wakes on the second sweep' "$OUT" "$NEW_C"
    lacks '11532-proof-wake-no-duty-wake: the proof-wake line seen on both sweeps does not wake' "$OUT" 'proof-wake:'
    contains '11532-proof-wake-no-duty-wake: the line is carried for the chief to read' "$OUT" "$PW"
fi

if want PL2; then
    pl_reset PL2; lists ""
    touch "$inbox.wait.proof-launch"
    CHIEF_WAIT_PROOF_LAUNCH_CMD="$STUB/pl.sh" after_sweep 1 'a stamp under 30 min'
    sleep 1
    check '11532-waiter-30-min-start: no start inside 30 minutes without a proof-wake line' 0 "$(count pl-args)"
    pl_reset PL2b; lists ""
    touch -d '31 minutes ago' "$inbox.wait.proof-launch"
    CHIEF_WAIT_PROOF_LAUNCH_CMD="$STUB/pl.sh" after_sweep 1 'a stamp over 30 min'
    check '11532-waiter-30-min-start: a start once 30 minutes have passed' 1 "$(pl_calls)"
fi

if want PL3; then
    pl_reset PL3; lists "$PW"
    CHIEF_WAIT_PROOF_LAUNCH=0 CHIEF_WAIT_PROOF_LAUNCH_CMD="$STUB/pl.sh" after_sweep 1 'launch off'
    sleep 1
    check '11532-waiter-launch-off: CHIEF_WAIT_PROOF_LAUNCH=0 starts nothing' 0 "$(count pl-args)"
fi

if want PL5; then
    pl_reset PL5; lists "$PW"
    pl_saved="$CHIEF_WAIT_PROOF_LAUNCH_CMD"; unset CHIEF_WAIT_PROOF_LAUNCH_CMD
    after_sweep 1 'a stubbed tick and no launcher override'
    export CHIEF_WAIT_PROOF_LAUNCH_CMD="$pl_saved"
    sleep 1
    check '11532-waiter-stub-tick-no-launcher: a stubbed CHIEF_WAIT_TICK starts no launcher' no "$([ -e "$inbox.wait.proof-launch" ] && echo yes || echo no)"
    check '11532-waiter-stub-tick-no-launcher: no proof-launch.sh process was left behind' 0 "$(pgrep -fc "proof-launch.sh --bucket $WORK" || true)"
fi

if [ "$fails" -ne 0 ]; then printf '%s FAILED\n' "$fails"; exit 1; fi
echo ALL PASS
