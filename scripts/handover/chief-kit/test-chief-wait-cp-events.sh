#!/usr/bin/env bash
# Promise: the waiter confirms a pending native-waiter registry entry, ignores the retired PR poller's leftover event files, P0 flag and coverage state, and polls every watched PR row over REST.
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

hung_confirm() {
    mkdir -p "$CP_STATE_DIR" || exit 1
    I="$(new_inbox hungconfirm)"; register_active "$I"
    printf '#!/bin/sh\nsleep 120\n' > "$STUB/hang-target.sh"
    CHIEF_WAIT_CHIEF_TARGET="$STUB/hang-target.sh" start "$I" "$WORK/hung.out"
    trap 'stop_waiter "$WPID"' EXIT
    printf 'hello\n' >> "$I"
    wait_exit "$WPID" 200
    check "(confirm) a hung registry confirm does not stall waiter startup: an inbox line still wakes" "WAKE telegram" "$(grep '^WAKE ' "$WORK/hung.out" | head -n 1)"
    check "(confirm) and that waiter exits 0" "0" "$rc"
    check "(confirm) and the hung confirm is reported unconfirmed" "1" "$(grep -c '^WARN cp-target-unconfirmed' "$WORK/hung.out.err")"
    [ "$fails" -eq 0 ]
}
CP_STATE_DIR="$WORK/hung-cp" hung_confirm &
hung_case=$!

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

I="$(new_inbox leftover)"; register_active "$I"
evt "$I" 1 p0 "$(date +%s)" 120 CONFLICT "CONFLICT acme/app#7 head=$HEAD40"
printf 'pollerdown last_ok=100\n' > "$PR_POLL_STATE_DIR/watchdog.P0.flag"
start "$I" "$WORK/leftover.out"
sleep 2.5
check "(retired) a leftover event file and P0 flag wake nothing" "0" "$(grep -c '^WAKE ' "$WORK/leftover.out")"
check "(retired) and the waiter is still running" "yes" "$(kill -0 "$WPID" 2>/dev/null && echo yes || echo no)"
stop_waiter "$WPID"
rm -f "$PR_POLL_STATE_DIR/watchdog.P0.flag"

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
fleet_watch unread acme/app; register_active "$I"
printf '#!/usr/bin/env bash\necho x >> "%s/gh.dead"\nexit 1\n' "$STUB" > "$STUB/gh-dead.sh"; chmod +x "$STUB/gh-dead.sh"
CHIEF_WAIT_GH=false CHIEF_WAIT_PR_WATCH_SEC=0 start "$I" "$WORK/unread.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 100
check "(unread) a watched pull request that cannot be read three times wakes" "WAKE pr-watch 7 repo=acme/app unread: three reads in a row failed, so nothing that changes there is seen" "$(grep '^WAKE pr-watch' "$WORK/unread.out" | head -n 1)"
check "(unread) after exactly three reads" "3" "$(grep -c . "$I.wait.prwatch.unread")"
stop_waiter "$WPID"
CHIEF_WAIT_GH="$STUB/gh-dead.sh" CHIEF_WAIT_PR_WATCH_SEC=0 start "$I" "$WORK/unread2.out" --doc "$FD" --workers-from "$FM"
n=0; while [ "$n" -lt 150 ] && [ "$(cat "$STUB/gh.dead" 2>/dev/null | grep -c x)" -lt 2 ]; do sleep 0.1; n=$((n + 1)); done
check "(unread) two more reads were tried" "yes" "$([ "$(grep -c x "$STUB/gh.dead")" -ge 2 ] && echo yes)"
check "(unread) and not again while it stays unread" "0" "$(grep -c '^WAKE pr-watch' "$WORK/unread2.out")"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
printf '%s\n' '{owner}/{repo}#99' 'acme/app#7' > "$I.wait.prwatch.unread"
start "$I" "$WORK/unread3.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(unread) a read that works, or a watch that is gone, clears the count" "0" "$(grep -c . "$I.wait.prwatch.unread")"
stop_waiter "$WPID"
rm -f "$STUB/gh.calls"
fleet_watch cov acme/app; poll_state; register_active "$I"
CHIEF_WAIT_PR_WATCH_REST=0 start "$I" "$WORK/cov.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(rest) leftover poller coverage state and the retired PR_WATCH_REST=0 do not stop the REST poll" "WAKE pr-watch 7 repo=acme/app head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/cov.out" | head -n 1)"
check "(rest) and the manifest holds the REST head" "$(printf 'b%.0s' $(seq 1 40))" "$(jq -r '.watch[0].head // "unreadable"' "$FM")"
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

wait "$hung_case" || fail "hung confirmation case failed"
[ -x "$TARGET" ] || [ -f "$TARGET" ] || fail "chief-target.sh is missing"
if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; else echo "$fails failure(s)"; exit 1; fi
