#!/usr/bin/env bash
# scripts/handover/chief-kit/graph-pass-detached.sh - start the graph pass so it
# outlives the chief that started it.
# Exit: 0 started or status shown, 1 the pass ended at once, 2 usage or no pass or launcher, 3 one is running, 4 the detached passes are used up, 143 stopped.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
graph-pass-detached.sh - start the graph pass so that it outlives the chief that started it.

usage: graph-pass-detached.sh start     run the pass until it is complete, five times at most
       graph-pass-detached.sh status    none, running or finished, with pid=, log= and pass_log=

status also names the outcome: resumable, continuing (a pass stopped at its cap, the next one goes
on); promoted (complete); failed rc=<n>; exhausted (still not complete after five passes, the
background process then ended with 4; it ends with 143 when it is stopped). pass_log= is the log to read for the result.

env:  GRAPH_PASS_SCRIPT, GRAPH_PASS_LOG, GRAPH_PASS_STATE_DIR
      (default: graphmap-himmel.sh, graphmap-himmel.log and detached/ in ~/.claude/graphmap-cadence)
exit of start: 0 started; 1 the pass ended at once, or its state could not be recorded and it was
      stopped; 2 usage, or the pass or a launcher is missing; 3 a pass or another start is running
exit of status: 0 for every answer
HELP
        exit 0 ;;
esac

PASS="${GRAPH_PASS_SCRIPT:-$HOME/.claude/graphmap-cadence/graphmap-himmel.sh}"
PASS_LOG="${GRAPH_PASS_LOG:-$HOME/.claude/graphmap-cadence/graphmap-himmel.log}"
STATE_DIR="${GRAPH_PASS_STATE_DIR:-$HOME/.claude/graphmap-cadence/detached}"
STATE="$STATE_DIR/graph-pass.state"
SERIES="$STATE_DIR/graph-pass.series"
MAX_PASSES=5
case "$0" in
    /*) SELF="$0" ;;
    */*) SELF="$(cd "${0%/*}" && pwd)/${0##*/}" ;;
    *) SELF="$PWD/$0" ;;
esac

state_val() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -n 1; }
series_val() { sed -n "s/^$1=//p" "$SERIES" 2>/dev/null | head -n 1; }

proc_has() {
    [ -n "$1" ] || return 1
    kill -0 "$1" 2>/dev/null || return 1
    case "$(ps -p "$1" -o args= 2>/dev/null)" in  # swallow-ok: ps failing means the pid is gone, which is the not-running answer
        *"$2"*) return 0 ;;
        *) return 1 ;;
    esac
}
pass_running() { proc_has "$1" graph-pass-detached || proc_has "$1" "$PASS"; }

CLAIM="$STATE_DIR/graph-pass.claim"
claim_try() {
    printf '%s\n' "$$" > "$CLAIM.$$" || return 1
    ln "$CLAIM.$$" "$CLAIM" 2>/dev/null  # swallow-ok: ln refusing an existing claim is the not-claimed answer
    rc=$?
    rm -f "$CLAIM.$$"
    return "$rc"
}
claim_takeover() {
    stale_holder="$1"
    mkdir "$CLAIM.takeover" 2>/dev/null || return 1  # swallow-ok: mkdir refusing means another starter is taking the claim over
    now="$(cat "$CLAIM" 2>/dev/null)"  # swallow-ok: a vanished claim reads empty, which only matches an empty holder
    if [ -z "$now" ]; then
        claim_try
        rc=$?
    elif [ "$now" = "$stale_holder" ]; then
        rm -f "$CLAIM"
        claim_try
        rc=$?
    else
        rc=1
    fi
    rmdir "$CLAIM.takeover"
    return "$rc"
}
claim_start() {
    claim_try && return 0
    holder="$(cat "$CLAIM" 2>/dev/null)"  # swallow-ok: a vanished claim reads empty and is taken over below
    proc_has "$holder" graph-pass-detached && return 1
    claim_takeover "$holder"
}
claim_release() {
    [ "$(cat "$CLAIM" 2>/dev/null)" = "$$" ] && rm -f "$CLAIM"  # swallow-ok: no claim file means nothing to release
}

cmd_status() {
    if [ ! -f "$STATE" ]; then echo none; return 0; fi
    pid="$(state_val pid)"; log="$(state_val log)"
    if pass_running "$pid"; then verdict=running; else verdict=finished; fi
    extra=""
    if [ -f "$SERIES" ]; then
        n="$(series_val pass)"; last="$(series_val last_exit)"; ser="$(series_val series)"
        if [ "$verdict" = running ]; then
            if [ "$last" = 4 ]; then extra=" resumable, continuing pass=$n last_exit=4"; else extra=" pass=$n"; fi
        else
            case "$ser" in
                promoted) extra=" promoted pass=$n last_exit=$last" ;;
                exhausted) extra=" exhausted pass=$n last_exit=$last" ;;
                *) extra=" failed rc=${last:-unknown} pass=$n last_exit=${last:-none}" ;;
            esac
        fi
    fi
    echo "$verdict$extra pid=$pid log=$log pass_log=$PASS_LOG"
}

series_write() {
    { printf 'pass=%s\n' "$2"; [ -z "$3" ] || printf 'last_exit=%s\n' "$3"; printf 'series=%s\n' "$1"; } > "$SERIES.tmp" \
        && mv -f "$SERIES.tmp" "$SERIES"
}

cmd_supervise() {
    n=0; last=""; child=""
    trap 'kill "$child" 2>/dev/null; series_write failed "$n" 143; exit 143' TERM INT HUP  # swallow-ok: the child may already be gone
    while [ "$n" -lt "$MAX_PASSES" ]; do
        n=$((n+1))
        series_write resuming "$n" "$last"
        echo "[pass $n start $(date '+%Y-%m-%d %H:%M:%S')]"
        "$PASS" < /dev/null &
        child=$!
        wait "$child"
        rc=$?
        last="$rc"
        echo "[pass $n exit rc=$rc $(date '+%Y-%m-%d %H:%M:%S')]"
        case "$rc" in
            0) series_write promoted "$n" "$rc"; return 0 ;;
            4) series_write resuming "$n" "$rc" ;;
            *) series_write failed "$n" "$rc"; return "$rc" ;;
        esac
    done
    series_write exhausted "$n" "$last"
    echo "[series exhausted after $n passes, last exit $last]"
    return 4
}

cmd_start() {
    mkdir -p "$STATE_DIR" || return 2
    if ! claim_start; then
        echo "graph-pass-detached: refused, another start is in progress (a start killed mid-way leaves $CLAIM*: remove them if no start is running)" >&2
        return 3
    fi
    trap claim_release EXIT
    if [ -f "$STATE" ]; then
        pid="$(state_val pid)"
        if pass_running "$pid"; then
            echo "graph-pass-detached: refused, a pass is already running: pid=$pid log=$(state_val log) pass_log=$PASS_LOG" >&2
            return 3
        fi
    fi
    [ -x "$PASS" ] || { echo "graph-pass-detached: the pass script is not executable: $PASS" >&2; return 2; }
    stamp="$(date +%Y%m%dT%H%M%S)"
    rm -f "$SERIES"
    log="$STATE_DIR/graph-pass-$stamp.log"

    if command -v setsid >/dev/null 2>&1; then
        launcher=setsid
        echo "[graph-pass-detached launcher=setsid $(date '+%Y-%m-%d %H:%M:%S')]" > "$log"
        setsid nohup bash "$SELF" supervise >> "$log" 2>&1 < /dev/null &  # t13b-ok: one bounded graph pass series started on request, not a service; it exits when the series ends
        pid=$!
    elif command -v python3 >/dev/null 2>&1; then
        launcher=python-setsid
        echo "[graph-pass-detached launcher=python-setsid $(date '+%Y-%m-%d %H:%M:%S')]" > "$log"
        python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' nohup bash "$SELF" supervise >> "$log" 2>&1 < /dev/null &  # t13b-ok: one bounded graph pass series started on request, not a service; it exits when the series ends
        pid=$!
    elif command -v systemd-run >/dev/null 2>&1; then
        launcher=systemd-run
        unit="graph-pass-$stamp"
        echo "[graph-pass-detached launcher=systemd-run unit=$unit $(date '+%Y-%m-%d %H:%M:%S')]" > "$log"
        systemd-run --user --quiet --unit="$unit" --collect \
            --property="StandardOutput=append:$log" --property="StandardError=append:$log" \
            --setenv="GRAPH_PASS_SCRIPT=$PASS" --setenv="GRAPH_PASS_STATE_DIR=$STATE_DIR" --setenv="GRAPH_PASS_LOG=$PASS_LOG" \
            bash "$SELF" supervise || return 2
        pid="$(systemctl --user show -p MainPID --value "$unit" 2>/dev/null)"  # swallow-ok: an empty pid is caught by the liveness check below
    else
        echo "graph-pass-detached: neither setsid nor systemd-run is available" >&2
        return 2
    fi

    sleep 0.2
    case "$pid" in ''|*[!0-9]*|0) pid=0 ;; esac
    if [ "$pid" -le 0 ] || { ! kill -0 "$pid" 2>/dev/null && { [ ! -f "$SERIES" ] || [ "$(series_val series)" = failed ]; }; }; then
        echo "graph-pass-detached: the pass exited at once; see $log" >&2
        return 1
    fi
    if ! { printf 'pid=%s\nlog=%s\nstarted=%s\nlauncher=%s\n' "$pid" "$log" "$stamp" "$launcher" > "$STATE.tmp" \
        && mv -f "$STATE.tmp" "$STATE"; }; then
        kill "$pid" 2>/dev/null  # swallow-ok: the pass may already be gone, which is what this wants
        echo "graph-pass-detached: could not record the state in $STATE_DIR; the pass was stopped" >&2
        return 1
    fi
    echo "graph-pass-detached: started pid=$pid log=$log pass_log=$PASS_LOG launcher=$launcher"
}

case "${1:-}" in
    start) cmd_start ;;
    status) cmd_status ;;
    supervise) cmd_supervise ;;
    *) echo "usage: graph-pass-detached.sh start|status" >&2; exit 2 ;;
esac
