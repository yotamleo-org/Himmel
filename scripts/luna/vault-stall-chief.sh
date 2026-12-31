#!/usr/bin/env bash
# scripts/luna/vault-stall-chief.sh — the luna vault's alert sink that tells the
# live chief first and falls back to scripts/luna/vault-stall-alert.sh (Telegram).
#
#   vault-stall-chief.sh <message...>
#
# A vault stall (cadence:vault-stall) and a stall repair (cadence:vault-stall-repair)
# go to the live T3 chief, or to the registered T3 chief if no live one is known.
# An unconfirmed T3 send, no chief, a failed send, a test-guard refusal
# or any other kind (HIMMEL_ALERT_KIND, default cadence:vault-stall) hands the same
# message to vault-stall-alert.sh, whose exit codes (0/1/2/77) and once-per-finding
# record apply. A chief-delivered line records no finding. An empty message exits 2.
#
# This sits outside scripts/cr's trust closure on purpose: vault-stall-alert.sh is
# inside it and must not reach the chief tools.
#
# Seams: vault-stall-alert.sh's: MERGE_BLOCK_ALERT_CMD, TELEGRAM_ACCESS_PATH,
# VAULT_STALL_ALERT_STATE.
set -uo pipefail

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
msg="$*"
if [ -z "$msg" ]; then
    echo "vault-stall-chief: no message given" >&2
    exit 2
fi

tell_chief() {
    local t3_rc=3
    case "${HIMMEL_ALERT_KIND:-cadence:vault-stall}" in cadence:vault-stall | cadence:vault-stall-repair) ;; *) return 1 ;; esac
    # shellcheck source=../lib/merge-block-alert.sh
    . "$_here/../lib/merge-block-alert.sh" || return 1
    t3_rc=0
    chief_alert_t3 "$msg" || t3_rc=$?
    case "$t3_rc" in 0) return 0 ;; 1) return 1 ;; esac
    chief_alert_registered "$msg"
}

if tell_chief; then
    exit 0
fi
exec bash "$_here/vault-stall-alert.sh" "$msg"
