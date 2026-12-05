#!/usr/bin/env bash
# scripts/t3/pr-poll-watchdog.sh - the independent watchdog of the station PR poller (himmel-pr-poll).
#
# Run by himmel-pr-poll-watchdog.timer (every 5 min) and by OnFailure= of the poller unit. It shares no code with the
# poller: it only reads heartbeat.json, state.json and chief-target.json, and it is the only writer of watchdog.state
# and watchdog.P0.flag in the poller's state dir. It has no effect on any PR.
#
# Poller down (only while <state dir>/enabled exists): the heartbeat is missing or older than 3 x its cadence_s, or the
# poller unit is failed. One Telegram alert per outage (hourly reminder) through the page sender
# (CHIEF_WAIT_PAGE_CMD, else merge-block-alert's bridge send), and directly to each active registered chief:
# `t3-send.sh --idempotency-key pp1|pollerdown|<last_ok> <threadId>` for mode=t3, watchdog.P0.flag (read by the waiter as
# a p0 wake) for mode=native-waiter. The flag is removed when the poller is healthy again.
# Unreachable target: one Telegram alert per condition (hourly reminder), Telegram only, naming the chief id, the epoch
# and the remedy, when for 15 min: the chief's oldest pending[] item or its inflight_digest is older than 15 min;
# the poller's consecutive send failures to that chief and epoch (heartbeat target_errors, reset by one good send)
# began over 15 min ago; its mode=t3 thread is missing or settled; or, 30 min after registration, its
# mode=native-waiter entry is still pending.
#
# rc 0 normally; rc 2 when jq is missing or the state dir cannot be used.
# Env seams: PR_POLL_STATE_DIR (~/.himmel/state/pr-poll), CP_STATE_DIR (~/.himmel/state/cp), PR_POLL_NOW (epoch s),
# PR_POLL_T3_SEND, PR_POLL_THREAD_LIST, PR_POLL_UNIT_FAILED (command; rc 0 = the poller unit is failed),
# CHIEF_WAIT_PAGE_CMD.
# Platform: Linux; bash 3.2-safe; jq.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || { echo "pr-poll-watchdog: cannot load scripts/lib/prim.sh" >&2; exit 2; }
DIR="${PR_POLL_STATE_DIR:-$HOME/.himmel/state/pr-poll}"
CP="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
NOW="${PR_POLL_NOW:-$(date +%s)}"
STATE="$DIR/watchdog.state"
FLAG="$DIR/watchdog.P0.flag"
REMIND=3600
PENDING_MAX=900
NATIVE_PENDING_MAX=1800
command -v jq >/dev/null 2>&1 || { echo "pr-poll-watchdog: jq is required" >&2; exit 2; }
mkdir -p "$DIR" || exit 2

page() {
    if [ -n "${CHIEF_WAIT_PAGE_CMD:-}" ]; then
        timeout -k 2 45 "$CHIEF_WAIT_PAGE_CMD" "$1" </dev/null >/dev/null 2>&1  # gnu-ok: Linux-only; swallow-ok: a failed page is not recorded as sent, so the next run sends it again
    else
        # shellcheck disable=SC2016  # $1/$2 expand in the child bash
        timeout -k 2 45 bash -c '. "$1" && chat="$(_mba_operator_chat)" && [ -n "$chat" ] && _mba_send "$chat" "$2" pr-poll-watchdog' _ "$REPO/scripts/lib/merge-block-alert.sh" "$1" </dev/null >/dev/null 2>&1  # gnu-ok: Linux-only; swallow-ok: a failed page is not recorded as sent, so the next run sends it again
    fi
}

t3_send() {
    local key="$1" thread="$2" msg="$3" f cmd
    f="$(mktemp "$DIR/.watchdog-msg.XXXXXX")" || return 1
    printf '%s\n' "$msg" > "$f"
    cmd="${PR_POLL_T3_SEND:-bash $REPO/scripts/t3/t3-send.sh}"
    # shellcheck disable=SC2086  # the seam is a command line
    timeout -k 2 150 $cmd --idempotency-key "$key" "$thread" "$f" </dev/null >/dev/null 2>&1  # gnu-ok: Linux-only
    local rc=$?
    rm -f "$f"
    return "$rc"
}

ROWS=""
row_get() { printf '%s\n' "$ROWS" | awk -F'\t' -v k="$1" '$1 == k { print; exit }'; }
row_put() { ROWS="$(printf '%s\n' "$ROWS" | awk -F'\t' -v k="$1" '$1 != k && NF')"$'\n'"$1"$'\t'"$2"$'\t'"$3"; }
row_del() { ROWS="$(printf '%s\n' "$ROWS" | awk -F'\t' -v k="$1" '$1 != k && NF')"; }

observe() {
    local key="$1" holds="$2" min="$3" row first last
    if [ "$holds" -ne 1 ]; then row_del "$key"; return 1; fi
    row="$(row_get "$key")"
    first="$(printf '%s' "$row" | cut -f2)"; last="$(printf '%s' "$row" | cut -f3)"
    [ -n "$first" ] || first="$NOW"
    if [ $((NOW - first)) -lt "$min" ]; then row_put "$key" "$first" "${last:-0}"; return 1; fi
    if [ -n "$last" ] && [ "$last" -gt 0 ] && [ $((NOW - last)) -lt "$REMIND" ]; then row_put "$key" "$first" "$last"; return 1; fi
    row_put "$key" "$first" "${last:-0}"
    return 0
}
alerted() {
    local first
    first="$(row_get "$1" | cut -f2)"
    row_put "$1" "${first:-$NOW}" "$NOW"
}

thread_state() {
    local cmd out
    cmd="${PR_POLL_THREAD_LIST:-bash $REPO/scripts/t3/thread-list.sh}"
    # shellcheck disable=SC2086  # the seam is a command line
    out="$(timeout -k 2 60 $cmd --no-procs 2>/dev/null </dev/null)" || { echo unreadable; return 0; }  # gnu-ok: Linux-only; a timeout reads as unknown
    printf '%s' "$out" | jq -r --arg t "$1" '(.threads | map(select(.threadId == $t)) | .[0].state) // "missing"' 2>/dev/null || echo unreadable
}

body() {
    ROWS=""
    [ ! -f "$STATE" ] || ROWS="$(cat "$STATE")"
    local enabled=0 hb_ts=0 cadence=60 last_ok=0 errs=0 hb_ok=0 stale=1 unit_failed=0 down=0
    [ -f "$DIR/enabled" ] && enabled=1
    if [ "$enabled" -eq 0 ]; then
        printf '' | atomic_write "$STATE"; rm -f "$FLAG"
        return 0
    fi
    if jq -e '(.ts | type) == "number" and (.cadence_s | type) == "number" and .cadence_s > 0' "$DIR/heartbeat.json" >/dev/null 2>&1; then
        hb_ok=1
        hb_ts="$(jq -r '.ts' "$DIR/heartbeat.json")"; cadence="$(jq -r '.cadence_s' "$DIR/heartbeat.json")"
        last_ok="$(jq -r '.last_ok // .ts' "$DIR/heartbeat.json")"
        errs="$(jq -r '.consecutive_errors // 0' "$DIR/heartbeat.json")"
        [ $((NOW - hb_ts)) -ge $((3 * cadence)) ] || stale=0
    fi
    # shellcheck disable=SC2086  # the seam is a command line
    if [ -n "${PR_POLL_UNIT_FAILED:-}" ]; then timeout -k 2 20 $PR_POLL_UNIT_FAILED >/dev/null 2>&1 </dev/null && unit_failed=1; else timeout -k 2 20 systemctl --user is-failed --quiet himmel-pr-poll.service >/dev/null 2>&1 </dev/null && unit_failed=1; fi  # gnu-ok: Linux-only; a timeout is rc 124, so the unit reads as unknown, not failed
    [ "$stale" -eq 1 ] || [ "$unit_failed" -eq 1 ] && down=1

    local targets
    targets="$(jq -r '(.chiefs // {}) | to_entries[] | [.key, (.value.epoch // 0), .value.mode, .value.state, (.value.threadId // "-"), (.value.inbox // "-"), (.value.registered_epoch // 0)] | @tsv' "$CP/chief-target.json" 2>/dev/null)"  # swallow-ok: no readable registry means no targets to alert

    if [ "$down" -eq 0 ]; then
        rm -f "$FLAG"
    elif printf '%s\n' "$targets" | awk -F'\t' '$3 == "native-waiter" && $4 == "active" { f = 1 } END { exit !f }'; then
        printf 'pollerdown last_ok=%s\n' "$last_ok" | atomic_write "$FLAG"
    fi

    if observe down "$down" 0; then
        local msg="PR-POLL DOWN: the station PR poller has stopped reporting (last ok $last_ok, now $NOW, unit failed=$unit_failed, consecutive errors=$errs). Chiefs fall back to their own PR watches until it is back."
        page "$msg" && alerted down
        local id epoch mode state thread reg
        while IFS=$'\t' read -r id epoch mode state thread _ reg; do
            [ -n "$id" ] && [ "$state" = active ] || continue
            if [ "$mode" = t3 ]; then t3_send "pp1|pollerdown|$last_ok" "$thread" "$msg" || true; fi  # swallow-ok: a failed direct send is not retried before the next hourly reminder; the Telegram page is the primary alert
        done <<EOF
$targets
EOF
    fi

    if [ "$hb_ok" -eq 1 ]; then
        local id epoch mode state thread reg oldest fl send_hold tcons tsince tstate hold alert_msg
        while IFS=$'\t' read -r id epoch mode state thread _ reg; do
            [ -n "$id" ] || continue
            hold=0
            if [ "$state" = active ]; then
                oldest="$(jq -r --arg c "$id" '[(.pending // [])[] | select(.chief == $c) | .at] | min // empty' "$DIR/state.json" 2>/dev/null)"  # swallow-ok: an unreadable state reads as no pending item
                fl="$(jq -r --arg c "$id" '.inflight_digest[$c].created // empty' "$DIR/state.json" 2>/dev/null)"  # swallow-ok: as above
                if { [ -n "$oldest" ] && [ $((NOW - oldest)) -gt "$PENDING_MAX" ]; } || { [ -n "$fl" ] && [ $((NOW - fl)) -gt "$PENDING_MAX" ]; }; then hold=1; fi
                alert_msg="PR-POLL target unreachable: chief $id (epoch $epoch) has had undelivered PR transitions for over 15 min. Remedy: register a successor with chief-target.sh register."
                if observe "stuck:$id:$epoch" "$hold" 0; then page "$alert_msg" && alerted "stuck:$id:$epoch"; fi
                send_hold=0
                read -r tcons tsince <<EOF
$(jq -r --arg c "$id" --argjson e "$epoch" '(.target_errors[$c] // {}) | select(.epoch == $e) | "\(.consecutive // 0) \(.since // 0)"' "$DIR/heartbeat.json" 2>/dev/null)
EOF
                case "${tcons:-0}" in ''|*[!0-9]*) tcons=0 ;; esac
                case "${tsince:-0}" in ''|*[!0-9]*) tsince=$NOW ;; esac
                if [ "${tcons:-0}" -gt 0 ] && [ $((NOW - tsince)) -ge "$PENDING_MAX" ]; then send_hold=1; fi
                if observe "senderr:$id:$epoch" "$send_hold" 0; then
                    page "PR-POLL target unreachable: sends to chief $id (epoch $epoch) have failed on every poll for 15 min. Remedy: register a successor with chief-target.sh register." && alerted "senderr:$id:$epoch"
                fi
                if [ "$mode" = t3 ]; then
                    tstate="$(thread_state "$thread")"
                    hold=0
                    case "$tstate" in missing|settled) hold=1 ;; esac
                    if observe "thread:$id:$epoch" "$hold" "$PENDING_MAX"; then
                        page "PR-POLL target unreachable: chief $id (epoch $epoch) thread $thread is $tstate. Remedy: register a successor with chief-target.sh register." && alerted "thread:$id:$epoch"
                    fi
                fi
            elif [ "$state" = pending ]; then
                hold=0
                [ "$mode" = native-waiter ] && [ $((NOW - reg)) -ge "$NATIVE_PENDING_MAX" ] && hold=1
                if observe "pending:$id:$epoch" "$hold" 0; then
                    page "PR-POLL target unreachable: native chief $id (epoch $epoch) is still pending 30 min after registration (its waiter never armed). Remedy: arm the waiter, or register a successor with chief-target.sh register." && alerted "pending:$id:$epoch"
                fi
            fi
        done <<EOF
$targets
EOF
    fi
    printf '%s\n' "$ROWS" | awk NF | atomic_write "$STATE"
}

with_lock "$DIR/watchdog.lock" body
