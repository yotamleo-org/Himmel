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
    case "${HIMMEL_ALERT_KIND:-cadence:vault-stall}" in cadence:vault-stall | cadence:vault-stall-repair | cadence:for-you) ;; *) return 1 ;; esac
    # shellcheck source=../lib/merge-block-alert.sh
    . "$_here/../lib/merge-block-alert.sh" && chief_alert_t3 "$msg"
}

if tell_chief; then
    exit 0
fi
exec bash "$_here/vault-stall-alert.sh" "$msg"
