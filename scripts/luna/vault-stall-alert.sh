#!/usr/bin/env bash
# scripts/luna/vault-stall-alert.sh — the operator alert sink for the luna
# vault's auto-commit STALL.
set -uo pipefail

if [ $# -eq 1 ]; then
    case "$1" in
        -h|--help)
            cat <<'EOF'
vault-stall-alert.sh — operator alert sink for Luna vault auto-commit stalls and cadence alerts.

Point LUNA_VAULT_ALERT_CMD at this script to deliver alerts over the operator DM
path (via merge-block-alert.sh).

Usage:
  vault-stall-alert.sh <message...>
  vault-stall-alert.sh -h | --help

Behavior:
  For cadence:vault-stall alerts, deduplication runs only when the resolved
  state path (VAULT_STALL_ALERT_STATE, or $HOME/.himmel/state/vault-stall-alert-last
  when unset/empty and HOME is non-empty) is non-empty and its directory exists (or
  can be created) and is writable; otherwise deduplication is skipped and the
  sender is called directly. When deduplication runs, a finding matching the
  recorded signature (with "for N min" stripped) within 7 days exits 0 without
  calling the sender again; otherwise the sender is called, and on any
  accepted result — including when nothing was sent (queued, kept for
  monitoring, or dropped as silent) — the script tries to write the signature
  to that state file. If that write fails (for example, an existing read-only
  state file), it warns on stderr and still exits 0, so the next call may pass
  the same finding to the sender again. Failed or refused sends record nothing.
  Other alert kinds are not deduplicated here.

Environment:
  HIMMEL_ALERT_KIND        Alert kind: cadence:*, failure-review, or
                           cache-health (default: cadence:vault-stall).
  VAULT_STALL_ALERT_STATE  Dedup state file for cadence:vault-stall
                           (default: $HOME/.himmel/state/vault-stall-alert-last).
  TELEGRAM_ACCESS_PATH     Path to access.json holding the operator chat id
                           (honored by merge-block-alert.sh).
  MERGE_BLOCK_ALERT_CMD    Optional sender command override (receives chat id,
                           text and alert kind; honored by merge-block-alert.sh).

Exit codes:
  0    Accepted by the sender (sent, queued, kept for monitoring, or dropped
       as silent), or skipped as a duplicate cadence:vault-stall finding within 7 days.
  2    No message, an empty message, or --help.
  77   Refused by the test guard; nothing sent and nothing recorded.
  1 or other non-zero
       Not delivered (helper load error, unreadable operator chat id, delivery
       failure, or lock error).
EOF
            exit 2
            ;;
    esac
fi

kind="${HIMMEL_ALERT_KIND:-}"
case "$kind" in cadence:?*|failure-review|cache-health|critic-no-review|doctor-fail) ;; *) kind=cadence:vault-stall ;; esac

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/merge-block-alert.sh
. "$_here/../lib/merge-block-alert.sh"
# shellcheck source=../lib/prim.sh
. "$_here/../lib/prim.sh" || exit 1

msg="$*"
if [ -z "$msg" ]; then
    echo "vault-stall-alert: no message given" >&2
    exit 2
fi

deliver() {
    local sig="${1:-}" chat
    if [ -n "$sig" ] && [ "$(cat "$state" 2>/dev/null)" = "$sig" ] && [ -n "$(find "$state" -mmin -10080 2>/dev/null)" ]; then
        echo "vault-stall-alert: same finding as the last one sent - not sent again" >&2
        return 0
    fi
    chat="$(_mba_operator_chat)" || chat=""
    if [ -z "$chat" ]; then
        echo "vault-stall-alert: no operator chat id readable - not delivered" >&2
        return 1
    fi
    _mba_send "$chat" "$msg" "$kind" || {
        echo "vault-stall-alert: delivery failed" >&2
        return 1
    }
    [ "${_MBA_REFUSED:-0}" != 1 ] || {
        echo "vault-stall-alert: refused by the test guard, nothing sent" >&2
        return 77
    }
    if [ -n "$sig" ]; then
        printf '%s\n' "$sig" >"$state" 2>/dev/null || echo "vault-stall-alert: could not record the finding in $state" >&2
    fi
    return 0
}

state="${VAULT_STALL_ALERT_STATE:-${HOME:+$HOME/.himmel/state/vault-stall-alert-last}}"
if [ "$kind" = cadence:vault-stall ] && [ -n "$state" ] && mkdir -p "$(dirname "$state")" 2>/dev/null && [ -w "$(dirname "$state")" ]; then
    sig="$(printf '%s' "$msg" | sed 's/ for [0-9][0-9]* min / /' | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cksum; } | cut -d' ' -f1)"
    with_lock "$state.lock" deliver "$sig"
    exit $?
fi
deliver
exit $?
