#!/usr/bin/env bash
# vault-stall-chief.sh <alert text...> — tells the live chief first, else hands it to vault-stall-alert.sh (Telegram).
# Every argument is alert text, so there is no help flag; an empty message exits 2.
# Stays outside scripts/cr's trust closure: vault-stall-alert.sh is inside it and must not reach the chief tools.
set -uo pipefail

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
msg="$*"
if [ -z "$msg" ]; then
    echo "vault-stall-chief: no message given" >&2
    exit 2
fi

tell_chief() {
    local chief guard_rc=0 t3_rc=3
    case "${HIMMEL_ALERT_KIND:-cadence:vault-stall}" in cadence:vault-stall | cadence:vault-stall-repair | cadence:for-you) ;; *) return 1 ;; esac
    # shellcheck source=../lib/merge-block-alert.sh
    if . "$_here/../lib/merge-block-alert.sh"; then
        t3_rc=0
        chief_alert_t3 "$msg" || t3_rc=$?
    fi
    case "$t3_rc" in 0) return 0 ;; 1) return 1 ;; esac
    if [ -z "${FAILURE_ROUTE_INBOX_SEND:-}" ]; then
        bash "$_here/../lib/test-run-guard" check --real vault-stall-chief || guard_rc=$?
        [ "$guard_rc" -ne 77 ] || return 1
    fi
    chief="$(bash "$_here/../eval/worker-digest/failure-route-notify.sh" live-chief 2>/dev/null)" || return 1
    [ -n "$chief" ] || return 1
    bash "${FAILURE_ROUTE_INBOX_SEND:-$_here/../handover/chief-kit/inbox-send.sh}" "$chief" "$msg" >/dev/null
}

if tell_chief; then
    exit 0
fi
exec bash "$_here/vault-stall-alert.sh" "$msg"
