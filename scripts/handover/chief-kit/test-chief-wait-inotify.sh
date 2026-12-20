#!/usr/bin/env bash
# Promise: the waiter blocks on inotifywait when it exists (never a 1 s sleep loop), wakes on an inbox line within seconds even while a slow sample runs, and retires the REST pr-watch poll for an uncovered row only when CHIEF_WAIT_PR_WATCH_REST=0 and the poller is active.
set -u
[ "$(uname -s)" = Linux ] || { echo "SKIP: chief-wait.sh is Linux-only"; exit 0; }
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }

WORK="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/chief-wait-inotify.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"; BIN="$WORK/bin"
mkdir -p "$STUB" "$BIN"
export STUB
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
[ ! -f "$STUB/tick.sleep" ] || sleep "$(cat "$STUB/tick.sleep")"
[ ! -f "$STUB/tick.mark" ] || touch "$STUB/tick.done"
if [ -f "$STUB/tick.append" ]; then printf 'late\n' >> "$(cat "$STUB/tick.append")"; rm -f "$STUB/tick.append"; fi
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
    *) printf '{"head":{"sha":"%s"},"comments":1,"review_comments":0,"state":"open","merged":false}\n' "$(printf 'b%.0s' $(seq 1 40))" ;;
esac
EOF
cat > "$BIN/inotifywait" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/inotify.calls"
[ ! -f "$STUB/inotify.fail" ] || exit 1
t=1 inc="" paths=()
while [ $# -gt 0 ]; do
    case "$1" in -t) t="$2"; shift ;; -e) shift ;; --include) inc="$2"; shift ;; -*) ;; *) paths+=("$1") ;; esac
    shift
done
# Like the kernel: a file watch stays on the inode it opened, a directory watch sees entries by name.
fds=()
for p in "${paths[@]}"; do [ -d "$p" ] || { exec {fd}<"$p"; fds+=("$fd"); }; done
sig() {
    for fd in "${fds[@]}"; do stat -L -c %s "/proc/$$/fd/$fd"; done  # gnu-ok: Linux-only suite
    for p in "${paths[@]}"; do
        [ ! -d "$p" ] || find "$p" -maxdepth 1 -type f -printf '%p %i %s %T@\n' | INC="$inc" awk 'ENVIRON["INC"] == "" || $1 ~ ENVIRON["INC"]'  # gnu-ok: Linux-only suite
    done
}
sig0="$(sig)"
n=0
while [ "$n" -lt $((t * 10)) ]; do
    [ "$(sig)" = "$sig0" ] || exit 0
    sleep 0.1; n=$((n + 1))
done
exit 2
EOF
chmod +x "$STUB/gh.sh" "$BIN/inotifywait"
export CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh"
export CHIEF_WAIT_INTERVAL=1000 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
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

OLD_PATH="$PATH"

I="$(new_inbox idle)"
rm -f "$STUB/inotify.calls"
PATH="$BIN:$OLD_PATH" start "$I" "$WORK/idle.out"
wait_file "$STUB/inotify.calls" "${I%/*}" || fail "(inotify) the idle waiter never called inotifywait on the inbox"
check "(inotify) the idle nap runs inotifywait on the inbox" "1" "$([ -f "$STUB/inotify.calls" ] && grep -qF -- " ${I%/*}" "$STUB/inotify.calls" && echo 1 || echo 0)"
printf 'hello\n' >> "$I"
wait_exit "$WPID" 150
check "(inotify) an inbox line still wakes the waiter" "WAKE telegram" "$(grep '^WAKE ' "$WORK/idle.out" | head -n 1)"
stop_waiter "$WPID"

I="$(new_inbox rename)"
rm -f "$STUB/inotify.calls"
PATH="$BIN:$OLD_PATH" CHIEF_WAIT_LIVENESS_SEC=15 start "$I" "$WORK/rename.out"
wait_file "$STUB/inotify.calls" "${I%/*}" || fail "(rename) the waiter never called inotifywait"
sleep 1
: >> "${I%/*}/other.md"
printf 'beat\n' > "$I.wait.sibling"
sleep 1
check "(rename) a sibling file in the inbox directory does not end the nap" "1" "$(wc -l < "$STUB/inotify.calls" | tr -d '[:space:]')"
printf 'hello\n' > "$I.new"
t0="$(date +%s)"
mv -f "$I.new" "$I"
wait_exit "$WPID" 200
took=$(( $(date +%s) - t0 ))
check "(rename) a line in an atomically replaced inbox wakes the waiter" "WAKE telegram" "$(grep '^WAKE ' "$WORK/rename.out" | head -n 1)"
check "(rename) within 4 s, not at the nap cap" "1" "$([ "$took" -le 4 ] && echo 1 || echo 0)"
stop_waiter "$WPID"

I="$(new_inbox off)"
rm -f "$STUB/inotify.calls"
PATH="$BIN:$OLD_PATH" CHIEF_WAIT_INOTIFY=0 start "$I" "$WORK/off.out"
sleep 2
check "(inotify) CHIEF_WAIT_INOTIFY=0 never calls inotifywait" "0" "$([ -f "$STUB/inotify.calls" ] && wc -l < "$STUB/inotify.calls" | tr -d '[:space:]' || echo 0)"
stop_waiter "$WPID"

I="$(new_inbox race)"
printf '%s\n' "$I" > "$STUB/tick.append"
t0="$(date +%s)"
PATH="$BIN:$OLD_PATH" start "$I" "$WORK/race.out"
wait_exit "$WPID" 100
took=$(( $(date +%s) - t0 ))
check "(race) a line written after the loop-top peek and before the nap wakes at once" "WAKE telegram" "$(grep '^WAKE ' "$WORK/race.out" | head -n 1)"
check "(race) well inside the 15 s nap cap" "1" "$([ "$took" -le 5 ] && echo 1 || echo 0)"
stop_waiter "$WPID"

for badmax in abc 0 15s; do
    I="$(new_inbox max-$badmax)"
    rm -f "$STUB/inotify.calls"
    PATH="$BIN:$OLD_PATH" CHIEF_WAIT_INOTIFY_MAX_SEC="$badmax" start "$I" "$WORK/max.out"
    sleep 3
    stop_waiter "$WPID"
    check "(max) CHIEF_WAIT_INOTIFY_MAX_SEC=$badmax falls back to a 1..15 s nap" "ok" "$(awk '{ for (i = 1; i < NF; i++) if ($i == "-t") { n++; if ($(i+1) < 1 || $(i+1) > 15) bad = 1 } } END { print (n > 0 && !bad) ? "ok" : "bad" }' "$STUB/inotify.calls" 2>/dev/null)"
done

I="$(new_inbox slow)"
printf '30\n' > "$STUB/tick.sleep"
start "$I" "$WORK/slow.out"
sleep 1.5
printf 'hello\n' >> "$I"
t0="$(date +%s)"
wait_exit "$WPID" 80
took=$(( $(date +%s) - t0 ))
check "(sample) an inbox line wakes the waiter while a 30 s sample is in flight" "WAKE telegram" "$(grep '^WAKE ' "$WORK/slow.out" | head -n 1)"
check "(sample) within 5 s" "1" "$([ "$took" -le 5 ] && echo 1 || echo 0)"
check "(sample) exit code 0" "0" "$rc"
check "(sample) the aborted sample leaves its stamp" "1" "$([ -e "$I.wait.sample-aborted" ] && echo 1 || echo 0)"
stop_waiter "$WPID"
printf '3\n' > "$STUB/tick.sleep"
start "$I" "$WORK/slow2.out"
sleep 1.5
printf 'again\n' >> "$I"
wait_exit "$WPID" 150
check "(sample) a second waiter on the same inbox is woken the same way" "WAKE telegram" "$(grep '^WAKE ' "$WORK/slow2.out" | head -n 1)"
check "(sample) the completed sample removes the abort stamp" "0" "$([ -e "$I.wait.sample-aborted" ] && echo 1 || echo 0)"
stop_waiter "$WPID"
rm -f "$STUB/tick.sleep"

I="$(new_inbox duty)"
mkdir -p "$WORK/duty"
printf '# chief\n\n## Results\n' > "$WORK/duty/chief.md"
printf '{"schema":1,"workers":[],"watch":[]}\n' > "$WORK/duty/chief.fleet.json"
cat > "$STUB/duty.sh" <<'EOF'
#!/usr/bin/env bash
sleep 4
touch "$STUB/duty.done"
EOF
rm -f "$STUB/duty.done"
CHIEF_WAIT_DUTY_CMD="$STUB/duty.sh" start "$I" "$WORK/duty.out" --doc "$WORK/duty/chief.md" --workers-from "$WORK/duty/chief.fleet.json"
sleep 2
printf 'hello\n' >> "$I"
wait_exit "$WPID" 150
check "(duty) an inbox line during the duty sweep does not abort it" "yes" "$([ -f "$STUB/duty.done" ] && echo yes || echo no)"
stop_waiter "$WPID"

HEAD40="$(printf 'a%.0s' $(seq 1 40))"
NOW_TS="$(date +%s)"
fleet_watch() {
    mkdir -p "$WORK/$1"
    FD="$WORK/$1/chief.md"; printf '# chief\n\n## Results\n' > "$FD"
    FW="$WORK/$1/ACME-1-N1-a.md"; printf '# worker\n\n## Results\n- 09:00 LIVE — started\n' > "$FW"
    FM="$WORK/$1/chief.fleet.json"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}],"watch":[{"pr":7,"head":"%s","comments":1,"reviews":0,"repo":"acme/other","state":"open"}]}\n' "$FW" "$HEAD40" > "$FM"
    I="$(new_inbox "$1")"
}
register_active() {
    printf '{"v":1,"chiefs":{"n1":{"nwo":"acme/app","mode":"native-waiter","inbox":"%s","state":"active","epoch":1,"press":"chief","primary":true,"token_sha256":"x"}}}\n' "$1" > "$CP_STATE_DIR/chief-target.json"
}
: > "$PR_POLL_STATE_DIR/enabled"
printf '{"ts":%s,"cadence_s":60,"repos":["acme/app"]}\n' "$NOW_TS" > "$PR_POLL_STATE_DIR/heartbeat.json"
printf '{"v":1,"open":{"acme/app":{"7":{"head":"%s","routed":"n1","routed_epoch":1}}}}\n' "$HEAD40" > "$PR_POLL_STATE_DIR/state.json"

rm -f "$STUB/gh.calls"
fleet_watch restdef; register_active "$I"
start "$I" "$WORK/restdef.out" --doc "$FD" --workers-from "$FM"
sleep 3
check "(rest) by default an uncovered row on an active poller makes no gh call" "0" "$([ -f "$STUB/gh.calls" ] && wc -l < "$STUB/gh.calls" | tr -d '[:space:]' || echo 0)"
stop_waiter "$WPID"

rm -f "$STUB/gh.calls"
fleet_watch reston; register_active "$I"
CHIEF_WAIT_PR_WATCH_REST=1 start "$I" "$WORK/reston.out" --doc "$FD" --workers-from "$FM"
wait_exit "$WPID" 60
check "(rest) CHIEF_WAIT_PR_WATCH_REST=1 still polls an uncovered row" "WAKE pr-watch 7 repo=acme/other head aaaaaaa→bbbbbbb" "$(grep '^WAKE pr-watch' "$WORK/reston.out" | head -n 1)"
stop_waiter "$WPID"

rm -f "$STUB/gh.calls"
fleet_watch restoff; register_active "$I"
CHIEF_WAIT_PR_WATCH_REST=0 start "$I" "$WORK/restoff.out" --doc "$FD" --workers-from "$FM"
sleep 3
check "(rest) CHIEF_WAIT_PR_WATCH_REST=0 on an active poller makes no gh call" "0" "$([ -f "$STUB/gh.calls" ] && wc -l < "$STUB/gh.calls" | tr -d '[:space:]' || echo 0)"
check "(rest) and does not wake" "0" "$(grep -c '^WAKE pr-watch' "$WORK/restoff.out")"
stop_waiter "$WPID"

I="$(new_inbox starve)"
printf '6\n' > "$STUB/tick.sleep"; : > "$STUB/tick.mark"; rm -f "$STUB/tick.done"
start "$I" "$WORK/starve1.out"
sleep 1.5
printf 'one\n' >> "$I"
wait_exit "$WPID" 80
check "(starve) the first line aborts the in-flight sample and wakes" "WAKE telegram" "$(grep '^WAKE ' "$WORK/starve1.out" | head -n 1)"
check "(starve) and that sample did not finish" "no" "$([ -f "$STUB/tick.done" ] && echo yes || echo no)"
stop_waiter "$WPID"
start "$I" "$WORK/starve2.out"
sleep 1.5
printf 'two\n' >> "$I"
wait_exit "$WPID" 150
check "(starve) the next waiter's sample runs to its end despite a new line" "yes" "$([ -f "$STUB/tick.done" ] && echo yes || echo no)"
check "(starve) and the line is delivered after it" "WAKE telegram" "$(grep '^WAKE ' "$WORK/starve2.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/tick.sleep" "$STUB/tick.mark" "$STUB/tick.done"

I="$(new_inbox inofail)"
: > "$STUB/inotify.fail"
PATH="$BIN:$OLD_PATH" start "$I" "$WORK/inofail.out"
sleep 2
printf 'hello\n' >> "$I"
t0="$(date +%s)"
wait_exit "$WPID" 150
took=$(( $(date +%s) - t0 ))
check "(inofail) a failing inotifywait falls back to the poll sleep, not the full nap" "1" "$([ "$took" -le 4 ] && echo 1 || echo 0)"
check "(inofail) and the line still wakes" "WAKE telegram" "$(grep '^WAKE ' "$WORK/inofail.out" | head -n 1)"
stop_waiter "$WPID"
rm -f "$STUB/inotify.fail"

I="$(new_inbox p1cap)"
register_active "$I"
evt() {
    local dir="$1.wait.cp-events" seq="$2" cls="$3" created="$4" dsecs="$5" kinds="$6"; shift 6
    mkdir -p "$dir"
    { printf 'cp-event v1\nclass: %s\ncreated: %s\ndigest_secs: %s\nkinds: %s\n---\n' "$cls" "$created" "$dsecs" "$kinds"; printf '%s\n' "$@"; } > "$dir/$(printf '%012d' "$seq")-$(printf '%016x' "$seq").evt"
}
evt "$I" 1 p1 "$(date +%s)" 4 GREEN_CLEAR "GREEN_CLEAR acme/app#7"
t0="$(date +%s)"
PATH="$BIN:$OLD_PATH" start "$I" "$WORK/p1cap.out"
wait_exit "$WPID" 120
took=$(( $(date +%s) - t0 ))
check "(p1cap) a p1 digest comes due on its own deadline, not a full nap later" "WAKE cp-pr GREEN_CLEAR" "$(grep '^WAKE ' "$WORK/p1cap.out" | head -n 1)"
check "(p1cap) within 8 s of a 4 s digest" "1" "$([ "$took" -le 8 ] && echo 1 || echo 0)"
stop_waiter "$WPID"

if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; else echo "$fails failure(s)"; exit 1; fi
