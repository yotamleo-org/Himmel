#!/usr/bin/env bash
# cadence-alert.sh — the one failure sink every generated cadence runner calls, so a failed worker is never silent.
# Usage: cadence-alert.sh fail <worker> <reason> <log-path> [<cause> [<do>]] | clear <worker>. Sends one Telegram DM per worker+reason until `clear`.
# Always exits 0 (alerting never changes a runner's status), except CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 makes `fail` exit 1 on an undelivered send.
set -u

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
state="${HOME:-}/.himmel/state"
alert_file="${CADENCE_ALERT_FILE:-$state/cadence-alerts.log}"
dedupe_dir="${CADENCE_ALERT_DEDUPE_DIR:-$state/cadence-alert-sent}"
send_cmd="${CADENCE_ALERT_SEND_CMD:-$_here/vault-stall-alert.sh}"
send_failed_mark="${CADENCE_ALERT_SEND_FAILED_MARK:-$state/cadence-alert-send-failed}"

# shellcheck source=../lib/resolve-bun.sh
[ -n "${HOME:-}" ] && . "$_here/../lib/resolve-bun.sh" 2>/dev/null && prefer_bun_on_path

_slug() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'; }
_hash() { printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cksum; } | cut -d' ' -f1 | cut -c1-16; }

send_then_mark() {
    HIMMEL_ALERT_KIND="$3" "$send_cmd" "$2" || return $?
    : > "$1" 2>/dev/null \
        || echo "cadence-alert: could not record dedupe sentinel $1" >&2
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
        printf '%s %s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$reason" "$log" >> "$alert_file" \
            || echo "cadence-alert: could not append to $alert_file" >&2
        sentinel="$dedupe_dir/$(_slug "$worker").$(_hash "$reason")"
        if [ ! -e "$sentinel" ]; then
            mark_rc=0
            send_then_mark "$sentinel" "$worker: $reason. Cause: $cause. Do: $todo. Log: $log" "${CADENCE_ALERT_KIND:-cadence:$(_slug "$worker")}" || mark_rc=$?
            if [ "$mark_rc" = 0 ]; then
                rm -f "$send_failed_mark" 2>/dev/null
            elif [ "$mark_rc" = 77 ]; then
                send_rc=1
                echo "cadence-alert: refused by the test guard, nothing sent for $worker $reason" >&2
            else
                send_rc=1
                echo "cadence-alert: Telegram send failed for $worker $reason" >&2
                mkdir -p "$(dirname "$send_failed_mark")" 2>/dev/null
                printf '%s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$worker" "$reason" > "$send_failed_mark" 2>/dev/null \
                    || echo "cadence-alert: could not write the send-failed marker $send_failed_mark" >&2
            fi
        fi
        ;;
    clear)
        worker="${2:-}"
        [ -n "$worker" ] && rm -f "$dedupe_dir/$(_slug "$worker")".*
        if [ "$worker" = vault-stall ]; then
            sink_state="${VAULT_STALL_ALERT_STATE:-$state/vault-stall-alert-last}"
            if [ -d "$(dirname "$sink_state")" ]; then
                # shellcheck source=../lib/prim.sh
                if . "$_here/../lib/prim.sh" 2>/dev/null; then with_lock "$sink_state.lock" rm -f -- "$sink_state"; else echo "cadence-alert: lib/prim.sh not loadable, vault-stall record left in place" >&2; fi
            fi
        fi
        ;;
    *)
        echo "usage: cadence-alert.sh fail <worker> <reason> <log> [<cause> [<do>]] | clear <worker>" >&2
        ;;
esac
[ "${CADENCE_ALERT_EXIT_ON_SEND_FAIL:-0}" = 1 ] && exit "${send_rc:-0}"
exit 0
