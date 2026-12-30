#!/usr/bin/env bash
# cadence-alert.sh — the one failure sink every generated cadence runner calls, so a failed worker is never silent.
# Usage: cadence-alert.sh fail <worker> <reason> <log-path> [<cause> [<do>]] | skip <worker> <verdict> <log-path> | clear <worker>. Sends one Telegram DM per worker+reason until `clear`.
#        cadence-alert.sh findings <worker> <doctor-output>: every FAIL and WARN of a run at once; the ones that are gone are over. Exit 3: no rows are kept here, nothing was told.
#        cadence-alert.sh noted <worker> <reason> <log-path>: the caller has told it itself.
# A job of the notes search is no failure while that is switched off on purpose: its row says so and nobody is told.
# Where the state database is on, an alert is a row per cause (scripts/state/alerts.mjs), shown on the Status page until `clear`. Telegram then gets only
# what needs the operator or can lose data; every other new cause is one line in the chief's inbox, the file or link ~/.himmel/state/chief-inbox.tsv,
# and so is an alert that gives no cause.
# CADENCE_ALERT_EACH=1: every new reason is news (a dated report), so it is told by reason and not by row. So is the one of security-audit, which names its new findings.
# A caller with its own CADENCE_ALERT_FILE keeps no rows; without rows Telegram gets all but an alert without a cause, without that inbox all of it.
# Always exits 0 (alerting never changes a runner's status), except as said above, and CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 makes `fail` exit 1 on an undelivered send.
set -u

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
state="${HOME:-}/.himmel/state"
alert_file="${CADENCE_ALERT_FILE:-$state/cadence-alerts.log}"
streak_dir="${CADENCE_ALERT_STREAK_DIR:-$state/cadence-skip-streak}"
dedupe_dir="${CADENCE_ALERT_DEDUPE_DIR:-$state/cadence-alert-sent}"
send_cmd="${CADENCE_ALERT_SEND_CMD:-$_here/vault-stall-alert.sh}"
send_failed_mark="${CADENCE_ALERT_SEND_FAILED_MARK:-$state/cadence-alert-send-failed}"
chief_inbox="$state/chief-inbox.tsv"
search_off="${QMD_DAEMON_OFF_FLAG:-$state/qmd-daemon.off}" # t13b-ok: reads the operator's off flag, starts nothing

# shellcheck source=../lib/resolve-bun.sh
[ -n "${HOME:-}" ] && . "$_here/../lib/resolve-bun.sh" 2>/dev/null && prefer_bun_on_path

_slug() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'; }
_hash() { printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cksum; } | cut -d' ' -f1 | cut -c1-16; }

rows() {
    [ -z "${CADENCE_ALERT_FILE:-}" ] && [ -n "${HOME:-}" ] && [ -f "$_here/../state/himmel-state.mjs" ] && command -v node >/dev/null 2>&1 || return 3
    CADENCE_ALERT_HISTORY="$alert_file" CADENCE_ALERT_HISTORY_SENT="$dedupe_dir" node "$_here/../state/himmel-state.mjs" alert "$@" </dev/null
}

deliver() { # <worker> <reason> <kind> <text>
    local worker="$1" reason="$2" rc=0
    HIMMEL_ALERT_KIND="$3" "$send_cmd" "$4" </dev/null || rc=$?
    if [ "$rc" = 0 ]; then
        rm -f "$send_failed_mark" 2>/dev/null
    elif [ "$rc" = 77 ]; then
        send_rc=1
        echo "cadence-alert: refused by the test guard, nothing sent for $worker $reason" >&2
    else
        send_rc=1
        echo "cadence-alert: Telegram send failed for $worker $reason" >&2
        mkdir -p "$(dirname "$send_failed_mark")" 2>/dev/null
        printf '%s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$reason" > "$send_failed_mark" 2>/dev/null \
            || echo "cadence-alert: could not write the send-failed marker $send_failed_mark" >&2
    fi
    return "$rc"
}

tell_chief() { # <text> <what it is>
    [ -z "${CADENCE_ALERT_SEND_CMD:-}" ] && [ -f "$chief_inbox" ] && printf '%s\t-\t-\tCHIEF: %s\n' "$1" "$2" >> "$chief_inbox"
}

# Tells what `rows` printed: one line "<who> <row> <text>" for each row that is due. A row nobody could be told about is due again next time.
tell() {
    local worker="$1" who id text sev="" kind=cadence:for-you
    case "$worker" in *-login-* | snyk-scan | graph-key-*) kind="cadence:$(_slug "$worker")" ;; esac # they have a row of their own in message-classes.json
    [ -z "${CADENCE_ALERT_SEVERITY:-}" ] || sev="[$CADENCE_ALERT_SEVERITY] "
    : > "$dedupe_dir/$(_slug "$worker").row" 2>/dev/null
    while IFS="$(printf '\t')" read -r who id text; do
        [ -n "$id" ] || continue
        if [ "$who" != chief ] || ! tell_chief "$sev$text" "alert $id"; then
            deliver "$worker" "$id" "$kind" "$sev$text" || { rows untold "$id"; continue; }
        fi
        rows told "$id" || echo "cadence-alert: could not record that $id was told" >&2
    done <<EOF
$2
EOF
}

# Without rows: one message per worker and reason until `clear`.
escalate() {
    local worker="$1" reason="$2" log="$3" cause="$4" todo="$5" sentinel lines text told=0 sev="" each="${CADENCE_ALERT_EACH:-0}"
    [ "$worker" != security-audit ] || each=1
    if lines="$(rows fail "$worker" "$reason" "$log" "$cause" "$todo")"; then
        [ "$each" = 1 ] || { tell "$worker" "$lines"; return 0; }
        : > "$dedupe_dir/$(_slug "$worker").row" 2>/dev/null
    fi
    [ -z "${CADENCE_ALERT_SEVERITY:-}" ] || sev="[$CADENCE_ALERT_SEVERITY] "
    sentinel="$dedupe_dir/$(_slug "$worker").$(_hash "$reason")"
    [ ! -e "$sentinel" ] || return 0
    text="${sev}$worker: $reason. Cause: $cause. Do: $todo. Log: $log"
    # without rows nothing has looked for a secret in these words, so the inbox gets the name only
    case "$cause" in unknown*) tell_chief "$(_slug "$worker") failed and gave no cause. Its words are in cadence-alerts.log." "alert" && told=1 ;; esac
    [ "$told" = 1 ] || deliver "$worker" "$reason" "${CADENCE_ALERT_KIND:-cadence:$(_slug "$worker")}" "$text" || return 0
    : > "$sentinel" 2>/dev/null \
        || echo "cadence-alert: could not record dedupe sentinel $sentinel" >&2
}

case "${1:-}" in
    fail)
        worker="${2:-unknown}" reason="${3:-unknown}" log="${4:-}"
        send_rc=0
        if [ -z "${5:-}" ] && [ "$worker" = qmd-reindex ] && [ "$reason" = rc-5 ]; then
            qmd_state="${CADENCE_ALERT_QMD_STATE:-$(dirname "${QMD_INDEX_PATH:-${INDEX_PATH:-${XDG_CACHE_HOME:-${HOME:-}/.cache}/qmd/index.sqlite}}")/reindex-state}"
            qmd_sum="$(sed -n 's/^summary=//p' "$qmd_state" 2>/dev/null | head -1)"
            [ "$(sed -n 's/^rc=//p' "$qmd_state" 2>/dev/null | head -1)" = 5 ] || qmd_sum=""
            if [ -n "$qmd_sum" ]; then
                set -- "$1" "$2" "$3" "${4:-}" "$qmd_sum" "${6:-bash scripts/luna/qmd-reindex.sh}"
            fi
        fi
        cause="${5:-unknown, see log}" todo="${6:-read the log}"
        cause="${cause//$'\n'/ }" todo="${todo//$'\n'/ }"
        mkdir -p "$(dirname "$alert_file")" "$dedupe_dir" 2>/dev/null
        case "$worker" in
            qmd-* | post-merge-keyword* | post-merge-*search*)
                if [ -e "$search_off" ]; then
                    printf '%s %s switched-off %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$log" >> "$alert_file"
                    since="$(date -r "$search_off" '+%Y-%m-%d %H:%M' 2>/dev/null)"
                    rows off "$worker" "the notes search is switched off on purpose${since:+ since $since}" "$log" && : > "$dedupe_dir/$(_slug "$worker").row"
                    exit 0
                fi
                ;;
        esac
        escalate "$worker" "$reason" "$log" "$cause" "$todo"
        printf '%s %s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$reason" "$log" >> "$alert_file" \
            || echo "cadence-alert: could not append to $alert_file" >&2
        ;;
    findings)
        worker="${2:-unknown}"
        send_rc=0
        mkdir -p "$(dirname "$alert_file")" "$dedupe_dir" 2>/dev/null
        lines="$(rows findings "$worker" "${3:-}")" || exit 3
        tell "$worker" "$lines"
        ;;
    noted)
        worker="${2:-unknown}"
        mkdir -p "$(dirname "$alert_file")" "$dedupe_dir" 2>/dev/null
        if lines="$(rows fail "$worker" "${3:-unknown}" "${4:-}" "" "")"; then
            : > "$dedupe_dir/$(_slug "$worker").row" 2>/dev/null
            id="$(printf '%s\n' "$lines" | cut -f2)"
            [ -z "$id" ] || rows told "$id"
        fi
        ;;
    skip)
        worker="${2:-unknown}" verdict="${3:-}" log="${4:-}" n=0
        verdict="${verdict:-<none>}"
        mkdir -p "$(dirname "$alert_file")" "$dedupe_dir" "$streak_dir" 2>/dev/null
        printf '%s %s skipped:%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$verdict" "$log" >> "$alert_file" \
            || echo "cadence-alert: could not append to $alert_file" >&2
        streak_file="$streak_dir/$(_slug "$worker")"
        [ -r "$streak_file" ] && n="$(cat "$streak_file" 2>/dev/null)"
        case "$n" in ''|*[!0-9]*) n=0 ;; esac
        n=$((n + 1))
        printf '%s\n' "$n" > "$streak_file" 2>/dev/null \
            || echo "cadence-alert: could not record the skip streak $streak_file" >&2
        send_rc=0
        if [ "$n" -ge 2 ]; then
            CADENCE_ALERT_SEVERITY=CRITICAL escalate "$worker" skipped-in-a-row "$log" \
                "$verdict, so the cadence did not run ($n skips in a row)" "run scripts/lib/usage-preflight.sh by hand and read the cadence log"
        fi
        ;;
    clear)
        worker="${2:-}"
        if [ -n "$worker" ]; then
            open=0 cleared=0
            for f in "$dedupe_dir/$(_slug "$worker")".*; do [ ! -e "$f" ] || open=1; done
            if [ "$open" = 1 ]; then rows clear "$worker" || cleared=$?; fi
            rm -f "$dedupe_dir/$(_slug "$worker")".* "$streak_dir/$(_slug "$worker")"
            # 3 = no rows are kept here; anything else is tried again at the next clear
            case "$cleared" in 0 | 3) ;; *) : > "$dedupe_dir/$(_slug "$worker").row" ;; esac
        fi
        if [ "$worker" = vault-stall ]; then
            sink_state="${VAULT_STALL_ALERT_STATE:-$state/vault-stall-alert-last}"
            if [ -d "$(dirname "$sink_state")" ]; then
                # shellcheck source=../lib/prim.sh
                if . "$_here/../lib/prim.sh" 2>/dev/null; then with_lock "$sink_state.lock" rm -f -- "$sink_state"; else echo "cadence-alert: lib/prim.sh not loadable, vault-stall record left in place" >&2; fi
            fi
        fi
        ;;
    *)
        echo "usage: cadence-alert.sh fail <worker> <reason> <log> [<cause> [<do>]] | skip <worker> <verdict> <log> | clear <worker> | findings <worker> <doctor-output> | noted <worker> <reason> <log>" >&2
        ;;
esac
[ "${CADENCE_ALERT_EXIT_ON_SEND_FAIL:-0}" = 1 ] && exit "${send_rc:-0}"
exit 0
