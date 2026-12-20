#!/usr/bin/env bash
set -u
[ "$(uname -s)" = Linux ] || { echo "SKIP: chief-wait.sh is Linux-only"; exit 0; }
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"
TARGET="$HERE/chief-target.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/chief-wait-cp-events.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
mkdir -p "$STUB"
export STUB
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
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
cat > "$STUB/gh.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/gh.calls"
case "$*" in
    *reviews*) printf '[]\n' ;;
    *) printf '{"head":{"sha":"%s"},"comments":1,"review_comments":0,"state":"%s","merged":%s}\n' "$(printf 'b%.0s' $(seq 1 40))" "${PR_STATE:-open}" "${PR_MERGED:-false}" ;;
esac
EOF
chmod +x "$STUB/gh.sh"
export CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export CHIEF_WAIT_DISPATCH="$STUB/no-dispatch.sh" CHIEF_WAIT_BUDGET="$STUB/no-op.sh"
export WAIT_SWEEP_CMD="$STUB/no-op.sh" WAIT_FOCUS_CMD="$STUB/no-op.sh"
export CHIEF_WAIT_PAGE_CMD="$STUB/no-op.sh" CHIEF_WAIT_PAGE_TIMEOUT=2
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks" HIMMEL_CONFIG_DIR="$WORK/no-conf"
export CHIEF_WAIT_GH="$STUB/gh.sh" CHIEF_WAIT_PR_WATCH_SEC=0
export CP_STATE_DIR="$WORK/cp" PR_POLL_STATE_DIR="$WORK/pp"
unset HIMMEL_FLAG_AUTO_GO HIMMEL_CP_TOKEN_FILE
mkdir -p "$CP_STATE_DIR" "$PR_POLL_STATE_DIR"
printf 'TICK 03:00 hb=1m workers=N1:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=quiet inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\n' > "$STUB/tick.line"
printf 'PROCEED\n' > "$STUB/bank"

wait_exit() {
    local n=0
    while [ "$n" -lt "${2:-60}" ]; do
        if ! kill -0 "$1" 2>/dev/null; then wait "$1"; rc=$?; return; fi
        sleep 0.1; n=$((n + 1))
    done
    rc=running
}
wait_file() {
    local n=0
    while [ "$n" -lt 80 ]; do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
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
register_active() {
    printf '{"v":1,"chiefs":{"n1":{"nwo":"acme/app","mode":"native-waiter","inbox":"%s","state":"%s","epoch":1,"press":"chief","primary":true,"token_sha256":"%s"}}}\n' "$1" "${2:-active}" "${3:-x}" > "$CP_STATE_DIR/chief-target.json"
}
evt() {
    local dir="$1.wait.cp-events" seq="$2" cls="$3" created="$4" dsecs="$5" kinds="$6"; shift 6
    mkdir -p "$dir"
    { printf 'cp-event v1\nclass: %s\ncreated: %s\ndigest_secs: %s\nkinds: %s\n---\n' "$cls" "$created" "$dsecs" "$kinds"; printf '%s\n' "$@"; } > "$dir/$(printf '%012d' "$seq")-$(printf '%016x' "$seq").evt"
}
HEAD40="$(printf 'a%.0s' $(seq 1 40))"

I="$(new_inbox p0)"; register_active "$I"
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
before="$(find "$I.wait.cp-events" -type f -printf '%p %T@\n' | sort)"
start "$I" "$WORK/p0.out"
wait_exit "$WPID"
check "(p0) a p0 file wakes the waiter with rc 0" "0" "$rc"
check "(p0) WAKE cp-pr <kinds>" "WAKE cp-pr CONFLICT" "$(grep '^WAKE ' "$WORK/p0.out" | head -n 1)"
check "(p0) the body line is class-tagged" "1" "$(grep -c "^P0 CONFLICT acme/app#7 head=$HEAD40" "$WORK/p0.out")"
check "(p0) the cursor holds the consumed seq" "1" "$(tr -d '[:space:]' < "$I.wait.cp-cursor")"
check "(p0) the waiter never wrote the event dir" "$before" "$(find "$I.wait.cp-events" -type f -printf '%p %T@\n' | sort)"
stop_waiter "$WPID"
start "$I" "$WORK/p0b.out"
sleep 2
check "(p0) a consumed file does not wake a re-armed waiter" "0" "$(grep -c '^WAKE ' "$WORK/p0b.out")"
evt "$I" 2 p0 "$(date +%s)" 120 CI_RED "CI_RED acme/app#7 head=$HEAD40"
wait_exit "$WPID"
check "(p0) a new seq after the cursor wakes it" "WAKE cp-pr CI_RED" "$(grep '^WAKE ' "$WORK/p0b.out" | head -n 1)"
stop_waiter "$WPID"

I="$(new_inbox p1)"; register_active "$I"
evt "$I" 1 p1 "$(date +%s)" 120 GREEN_CLEAR "GREEN_CLEAR acme/app#7 head=$HEAD40"
start "$I" "$WORK/p1.out"
sleep 2.5
check "(p1) a fresh p1 file does not wake" "0" "$(grep -c '^WAKE ' "$WORK/p1.out")"
stop_waiter "$WPID"
I="$(new_inbox p1old)"; register_active "$I"
evt "$I" 1 p1 "$(( $(date +%s) - 200 ))" 120 GREEN_CLEAR "GREEN_CLEAR acme/app#7 head=$HEAD40"
evt "$I" 2 ride "$(date +%s)" 120 CLOSED "CLOSED acme/app#9"
start "$I" "$WORK/p1old.out"
wait_exit "$WPID"
check "(p1) a p1 file older than its header's 120 s wakes" "WAKE cp-pr CLOSED,GREEN_CLEAR" "$(grep '^WAKE ' "$WORK/p1old.out" | head -n 1)"
check "(p1) the ride file joins the digest" "1" "$(grep -c '^RIDE CLOSED acme/app#9' "$WORK/p1old.out")"
stop_waiter "$WPID"
I="$(new_inbox p1hdr)"; register_active "$I"
evt "$I" 1 p1 "$(( $(date +%s) - 200 ))" 1000 GREEN_CLEAR "GREEN_CLEAR acme/app#7 head=$HEAD40"
start "$I" "$WORK/p1hdr.out"
sleep 2.5
check "(p1) the constant comes from the file header (1000 s keeps it waiting)" "0" "$(grep -c '^WAKE ' "$WORK/p1hdr.out")"
stop_waiter "$WPID"

I="$(new_inbox ride)"; register_active "$I"
evt "$I" 1 ride "$(date +%s)" 120 CLOSED "CLOSED acme/app#9"
start "$I" "$WORK/ride.out"
wait_file "$I.wait.housekeeping" "cp-ride" || fail "(ride) no housekeeping buffer row"
check "(ride) a ride-only file is buffered as cp-ride" "1" "$(grep -c '^cp-ride CLOSED' "$I.wait.housekeeping" 2>/dev/null)"
check "(ride) the buffered row keeps the repo and PR of the event" "1" "$(grep -c '^cp-ride CLOSED .*acme/app#9' "$I.wait.housekeeping" 2>/dev/null)"
check "(ride) and does not wake" "0" "$(grep -c '^WAKE ' "$WORK/ride.out")"
check "(ride) the cursor passes it" "1" "$(tr -d '[:space:]' < "$I.wait.cp-cursor")"
stop_waiter "$WPID"

I="$(new_inbox rideorder)"; register_active "$I"
evt "$I" 1 ride "$(date +%s)" 120 CLOSED "CLOSED acme/app#9"
mkdir -p "$WORK/shim"
cat > "$WORK/shim/date" <<'EOF'
#!/bin/sh
if [ -e "$SHIM_INBOX.wait.cp-cursor" ] && [ ! -s "$SHIM_INBOX.wait.housekeeping.since" ] && [ ! -e "$SHIM_INBOX.wait.housekeeping" ]; then echo cursor-before-buffer >> "$SHIM_TRACE"; fi
exec /usr/bin/date "$@"
EOF
chmod +x "$WORK/shim/date"
SHIM_INBOX="$I" SHIM_TRACE="$WORK/shim.trace"; export SHIM_INBOX SHIM_TRACE
OLD_PATH="$PATH"; PATH="$WORK/shim:$PATH"
start "$I" "$WORK/rideorder.out"
PATH="$OLD_PATH"
wait_file "$I.wait.housekeeping" "cp-ride" || fail "(ride order) no housekeeping buffer row"
wait_file "$I.wait.cp-cursor" "1" || fail "(ride order) the cursor never passed the file"
check "(ride order) the ride row is buffered before the cursor moves" "0" "$(touch "$WORK/shim.trace"; grep -c '^cursor-before-buffer' "$WORK/shim.trace")"
stop_waiter "$WPID"

I="$(new_inbox widecursor)"; register_active "$I"
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
printf '1000000000000\n' > "$I.wait.cp-cursor"
start "$I" "$WORK/widecursor.out"
wait_exit "$WPID"
check "(cursor) a 13-digit cursor is rejected like the poller does, so the first event still wakes" "WAKE cp-pr CONFLICT" "$(grep '^WAKE ' "$WORK/widecursor.out" | head -n 1)"
stop_waiter "$WPID"

I="$(new_inbox hungconfirm)"; register_active "$I"
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
printf '#!/bin/sh\nsleep 120\n' > "$STUB/hang-target.sh"
CHIEF_WAIT_CHIEF_TARGET="$STUB/hang-target.sh"; export CHIEF_WAIT_CHIEF_TARGET
start "$I" "$WORK/hung.out"
unset CHIEF_WAIT_CHIEF_TARGET
wait_exit "$WPID" 200
check "(confirm) a hung registry confirm does not stall waiter startup: the p0 still wakes" "WAKE cp-pr CONFLICT" "$(grep '^WAKE ' "$WORK/hung.out" | head -n 1)"
check "(confirm) and the hung confirm is reported unconfirmed" "1" "$(grep -c '^WARN cp-target-unconfirmed' "$WORK/hung.out.err")"
stop_waiter "$WPID"

I="$(new_inbox pendevt)"; register_active "$I" pending
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
start "$I" "$WORK/pendevt.out"
sleep 2
check "(p0) a pending entry's event files are not consumed" "0" "$(grep -c '^WAKE ' "$WORK/pendevt.out")"
stop_waiter "$WPID"

I="$(new_inbox unread)"; register_active "$I"
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
printf '1\n' > "$I.wait.cp-cursor"
chmod 000 "$I.wait.cp-events/$(printf '%012d' 1)-$(printf '%016x' 1).evt"
evt "$I" 2 p0 "$(date +%s)" 120 CI_RED "CI_RED acme/app#7 head=$HEAD40"
start "$I" "$WORK/unread.out"
wait_exit "$WPID"
check "(p0) an unreadable file already behind the cursor does not block a later event" "WAKE cp-pr CI_RED" "$(grep '^WAKE ' "$WORK/unread.out" | head -n 1)"
stop_waiter "$WPID"

I="$(new_inbox flag)"; register_active "$I"
printf 'pollerdown last_ok=100\n' > "$PR_POLL_STATE_DIR/watchdog.P0.flag"
start "$I" "$WORK/flag.out"
wait_exit "$WPID"
check "(flag) watchdog.P0.flag wakes an active target as a p0" "WAKE cp-pr poller-down" "$(grep '^WAKE ' "$WORK/flag.out" | head -n 1)"
stop_waiter "$WPID"
start "$I" "$WORK/flag2.out"
sleep 2
check "(flag) the same flag content does not wake twice" "0" "$(grep -c '^WAKE ' "$WORK/flag2.out")"
printf 'pollerdown last_ok=200\n' > "$PR_POLL_STATE_DIR/watchdog.P0.flag"
wait_exit "$WPID"
check "(flag) a new outage wakes again" "WAKE cp-pr poller-down" "$(grep '^WAKE ' "$WORK/flag2.out" | head -n 1)"
stop_waiter "$WPID"
I="$(new_inbox flagpend)"; register_active "$I" pending
start "$I" "$WORK/flag3.out"
sleep 2
check "(flag) a pending entry ignores the flag" "0" "$(grep -c '^WAKE ' "$WORK/flag3.out")"
stop_waiter "$WPID"
rm -f "$PR_POLL_STATE_DIR/watchdog.P0.flag"

TOKDIR="$WORK/tok"; mkdir -p "$TOKDIR"; printf 'role-token-value' > "$TOKDIR/t.token"
THASH="$(sha256sum "$TOKDIR/t.token" | cut -d' ' -f1)"
I="$(new_inbox conf)"; register_active "$I" pending "$THASH"
HIMMEL_CP_TOKEN_FILE="$TOKDIR/t.token" start "$I" "$WORK/conf.out"
n=0; while [ "$n" -lt 60 ] && [ "$(jq -r '.chiefs.n1.state' "$CP_STATE_DIR/chief-target.json")" != active ]; do sleep 0.1; n=$((n + 1)); done
check "(confirm) the first arm turns a pending entry active" "active" "$(jq -r '.chiefs.n1.state' "$CP_STATE_DIR/chief-target.json")"
check "(confirm) a good token prints no WARN" "0" "$(grep -c 'WARN cp-target-unconfirmed' "$WORK/conf.out.err")"
stop_waiter "$WPID"
I="$(new_inbox confbad)"; register_active "$I" pending "$THASH"
printf 'other' > "$TOKDIR/bad.token"
HIMMEL_CP_TOKEN_FILE="$TOKDIR/bad.token" start "$I" "$WORK/confbad.out"
wait_file "$WORK/confbad.out.err" "WARN cp-target-unconfirmed" || fail "(confirm) no WARN for a wrong token"
check "(confirm) a wrong token leaves the entry pending" "pending" "$(jq -r '.chiefs.n1.state' "$CP_STATE_DIR/chief-target.json")"
check "(confirm) the waiter still runs" "yes" "$(kill -0 "$WPID" 2>/dev/null && echo yes || echo no)"
stop_waiter "$WPID"
I="$(new_inbox confnone)"; rm -f "$CP_STATE_DIR/chief-target.json"
start "$I" "$WORK/confnone.out"
sleep 1.5
check "(confirm) an inbox with no registry entry warns nothing" "0" "$(grep -c 'WARN cp-target-unconfirmed' "$WORK/confnone.out.err")"
stop_waiter "$WPID"

NOW_TS="$(date +%s)"
poll_state() {
    : > "$PR_POLL_STATE_DIR/enabled"
    printf '{"ts":%s,"cadence_s":60,"repos":["acme/app"]}\n' "$NOW_TS" > "$PR_POLL_STATE_DIR/heartbeat.json"
    printf '{"v":1,"open":{"acme/app":{"7":{"head":"%s","routed":"n1","routed_epoch":1}}}}\n' "${POLL_HEAD:-$HEAD40}" > "$PR_POLL_STATE_DIR/state.json"
}
fleet_watch() {
    mkdir -p "$WORK/$1"
    FD="$WORK/$1/chief.md"; printf '# chief\n\n## Results\n' > "$FD"
    FW="$WORK/$1/ACME-1-N1-a.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$FW"
    FM="$WORK/$1/chief.fleet.json"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}],"watch":[{"pr":7,"head":"%s","comments":1,"reviews":0,"repo":"%s","state":"open"}]}\n' "$FW" "$HEAD40" "$2" > "$FM"
    I="$(new_inbox "$1")"
}
rm -f "$STUB/gh.calls"
fleet_watch cov acme/app; poll_state; register_active "$I"
start "$I" "$WORK/cov.out" --doc "$FD" --workers-from "$FM"
sleep 3
check "(skip) a covered row on an active inbox makes no gh call" "0" "$([ -f "$STUB/gh.calls" ] && wc -l < "$STUB/gh.calls" | tr -d '[:space:]' || echo 0)"
check "(skip) and does not wake" "0" "$(grep -c '^WAKE pr-watch' "$WORK/cov.out")"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch unconf acme/app; poll_state; register_active "$I" pending
start "$I" "$WORK/unconf.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(skip) an unconfirmed inbox polls every row as today" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/unconf.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch adopter acme/other; poll_state; register_active "$I"
start "$I" "$WORK/adopter.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(skip) a repo the poller does not poll is still polled" "WAKE pr-watch 7 repo=acme/other head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/adopter.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch stale acme/app; poll_state; register_active "$I"
printf '{"ts":%s,"cadence_s":60,"repos":["acme/app"]}\n' "$((NOW_TS - 400))" > "$PR_POLL_STATE_DIR/heartbeat.json"
start "$I" "$WORK/stale.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(skip) a stale poller heartbeat gives the row back to the waiter" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/stale.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch notopen acme/app; poll_state; register_active "$I"
printf '{"v":1,"open":{"acme/app":{"8":{"head":"x"}}}}\n' > "$PR_POLL_STATE_DIR/state.json"
start "$I" "$WORK/notopen.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(skip) a PR not yet in the poller's open set is still polled" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/notopen.out" | head -n 1)"
stop_waiter "$WPID"

HEADB="$(printf 'b%.0s' $(seq 1 40))"
rm -f "$STUB/gh.calls"
fleet_watch headmove acme/app; POLL_HEAD="$HEADB" poll_state; register_active "$I"
start "$I" "$WORK/headmove.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(head) a covered row whose poller head moved still wakes on the head change" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/headmove.out" | head -n 1)"
check "(head) without a REST call" "0" "$([ -f "$STUB/gh.calls" ] && wc -l < "$STUB/gh.calls" | tr -d '[:space:]' || echo 0)"
check "(head) and the manifest row now holds the new head" "$HEADB" "$(jq -r '.watch[0].head' "$FM")"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch adopt acme/app; POLL_HEAD="$HEADB" poll_state; register_active "$I"
start "$I" "$WORK/adopt.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(head) a watch row adopted with an older head is reconciled before it counts as covered" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/adopt.out" | head -n 1)"
stop_waiter "$WPID"
start "$I" "$WORK/adopt2.out" --doc "$FD" --workers-from "$FM"
sleep 3
check "(head) the waiter is still running after it sampled the reconciled row" "yes" "$(kill -0 "$WPID" 2>/dev/null && echo yes || echo no)"
check "(head) once reconciled, the covered row is quiet" "0" "$(grep -c '^WAKE pr-watch' "$WORK/adopt2.out")"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch foreign acme/app; poll_state; register_active "$I"
printf '{"v":1,"open":{"acme/app":{"7":{"head":"%s","routed":"n2","routed_epoch":1}}}}\n' "$HEAD40" > "$PR_POLL_STATE_DIR/state.json"
printf '{"v":1,"chiefs":{"n1":{"nwo":"acme/app","mode":"native-waiter","inbox":"%s","state":"active","epoch":1,"press":"chief","primary":false,"token_sha256":"x"},"n2":{"nwo":"acme/app","mode":"native-waiter","inbox":"%s/other.md","state":"active","epoch":1,"press":"chief","primary":true,"token_sha256":"y"}}}\n' "$I" "$WORK" > "$CP_STATE_DIR/chief-target.json"
start "$I" "$WORK/foreign.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(route) a row the poller routes to another chief's inbox is still polled by this waiter" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/foreign.out" | head -n 1)"
stop_waiter "$WPID"

rm -f "$STUB/gh.calls"
fleet_watch nohead acme/app; poll_state; register_active "$I"
jq 'del(.watch[0].head)' "$FM" > "$FM.tmp" || fail "cannot delete the fixture head"
mv "$FM.tmp" "$FM" || fail "cannot replace the fixture manifest"
[ "$(jq -r '.watch[0] | has("head")' "$FM")" = false ] || fail "the fixture row still has a head"
start "$I" "$WORK/nohead.out" --doc "$FD" --workers-from "$FM"
n=0; while [ "$n" -lt 60 ] && [ "$(jq -r '.watch[0].head // "unset"' "$FM")" = unset ]; do sleep 0.1; n=$((n + 1)); done
check "(head) a covered row with no recorded head gets the poller's head as its baseline" "$HEAD40" "$(jq -r '.watch[0].head // "unset"' "$FM")"
sleep 1.5
check "(head) the baseline is silent and makes no REST call" "0" "$(grep -c '^WAKE pr-watch' "$WORK/nohead.out")$([ -f "$STUB/gh.calls" ] && wc -l < "$STUB/gh.calls" | tr -d '[:space:]')"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch nopollhead acme/app; poll_state; register_active "$I"
printf '{"v":1,"open":{"acme/app":{"7":{"routed":"n1","routed_epoch":1}}}}\n' > "$PR_POLL_STATE_DIR/state.json"
start "$I" "$WORK/nopollhead.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(head) a covered row whose poller head is missing falls back to the REST poll" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/nopollhead.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch shorthead acme/app; poll_state; register_active "$I"
printf '{"v":1,"open":{"acme/app":{"7":{"head":"abc123","routed":"n1","routed_epoch":1}}}}\n' > "$PR_POLL_STATE_DIR/state.json"
start "$I" "$WORK/shorthead.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(head) a covered row whose poller head is not 40 hex falls back to the REST poll" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/shorthead.out" | head -n 1)"
check "(head) and the manifest holds the REST head, never the short one" "$HEADB" "$(jq -r '.watch[0].head // "unreadable"' "$FM")"
stop_waiter "$WPID"

for end in merged:true closed:false; do
    word="${end%:*}"
    rm -f "$STUB/gh.calls"
    fleet_watch "gone$word" acme/app; poll_state; register_active "$I"
    printf '{"v":1,"open":{"acme/app":{}}}\n' > "$PR_POLL_STATE_DIR/state.json"
    PR_STATE=closed PR_MERGED="${end#*:}" start "$I" "$WORK/gone$word.out" --doc "$FD" --workers-from "$FM"
    wait_exit "$WPID" 60
    check "(gone) a $word watched PR out of the live poller's open set still wakes" "1" "$(grep -c "^WAKE pr-watch 7 .*state open→$word" "$WORK/gone$word.out")"
    stop_waiter "$WPID"
done

[ -x "$TARGET" ] || [ -f "$TARGET" ] || fail "chief-target.sh is missing"
if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; else echo "$fails failure(s)"; exit 1; fi
