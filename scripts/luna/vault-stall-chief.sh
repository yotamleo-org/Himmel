#!/usr/bin/env bash
# scripts/luna/vault-stall-chief.sh — the luna vault's alert sink that tells the
# live chief first and falls back to scripts/luna/vault-stall-alert.sh (Telegram).
set -uo pipefail

if [ $# -eq 1 ]; then
    case "$1" in
        -h|--help)
            cat <<'EOF'
vault-stall-chief.sh — alert sink that notifies the live chief first and falls back to vault-stall-alert.sh.

Usage:
  vault-stall-chief.sh <message...>
  vault-stall-chief.sh -h | --help

Behavior:
  For HIMMEL_ALERT_KIND values cadence:vault-stall (default),
  cadence:vault-stall-repair, and cadence:for-you, tries to deliver the
  message to the live T3 chief (via merge-block-alert.sh) and, if no T3
  route handled or rejected it, to the legacy live chief inbox (via
  failure-route-notify.sh and inbox-send.sh, unless the test guard refuses).
  A chief-delivered message exits 0 without recording a deduplication finding.
  If chief delivery does not succeed, or for any other alert kind, hands the
  same message to vault-stall-alert.sh, whose deduplication and exit codes
  apply.

Environment:
  HIMMEL_ALERT_KIND        Alert kind (default: cadence:vault-stall).
  FAILURE_ROUTE_INBOX_SEND Optional inbox-sender command override (when set,
                           skips the test-run-guard check).
  FAILURE_ROUTE_SWEEP_CMD  Honored by failure-route-notify.sh when resolving
                           the legacy live chief.
  MERGE_BLOCK_ALERT_CMD    Honored by vault-stall-alert.sh on fallback.
  TELEGRAM_ACCESS_PATH     Honored by vault-stall-alert.sh on fallback.
  VAULT_STALL_ALERT_STATE  Honored by vault-stall-alert.sh on fallback.

Exit codes:
  0    Delivered to the live chief, or accepted/deduplicated by
       vault-stall-alert.sh.
  2    No message, empty message, lone -h/--help, or vault-stall-alert.sh
       exit 2.
  77   Refused by the test guard on vault-stall-alert.sh fallback.
  1 or other non-zero
       Fallback delivery failure from vault-stall-alert.sh.
EOF
            exit 2
            ;;
    esac
fi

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
