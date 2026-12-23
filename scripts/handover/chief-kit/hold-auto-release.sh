#!/usr/bin/env bash
# scripts/handover/chief-kit/hold-auto-release.sh - release every date hold whose --until is past.
# Usage: hold-auto-release.sh [--help]
# Platform guard: POSIX bash 3.2+ (shell-only harness).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/ticket-status.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/ticket-status.sh"

help() {
    cat <<'TXT'
usage: hold-auto-release.sh

Releases each expired date hold. A key is one when its newest hold or hold-release row
with result=moved in status-events.jsonl is a hold with kind=date and an until before
today (UTC); the until date itself still holds. Each is released with
`ticket-hold.sh <KEY> --release --owner hold-expiry`, which removes the held label,
reads it back and appends the hold-release row (the state DB ingests it as
ticket.hold-released). A failed release prints a WARN and leaves the hold row newest,
so the next run retries it; once released, a second run releases nothing.

Output: nothing when no hold has expired, else one line
  hold-auto-release=<released>/<expired>[ released=KEY,...][ failed=KEY,...]
Exit: 0 every expired hold released or none; 1 a release failed or the log is unreadable.
Env: HOLD_AUTO_RELEASE_TODAY (YYYY-MM-DD, default today UTC),
HOLD_AUTO_RELEASE_HOLD_CMD (default `bash <here>/ticket-hold.sh`), TICKET_STATUS_STATE_DIR.
TXT
}

case "${1:-}" in
    -h | --help) help; exit 0 ;;
    "") ;;
    *) help >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || { echo "hold-auto-release: jq not found" >&2; exit 1; }

today="${HOLD_AUTO_RELEASE_TODAY:-}"
[ -n "$today" ] || today=$(date -u +%Y-%m-%d)
[[ "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "hold-auto-release: bad HOLD_AUTO_RELEASE_TODAY: $today" >&2; exit 2; }
log="$(ts_state_dir)/status-events.jsonl"
[ -e "$log" ] || exit 0
[ -r "$log" ] || { echo "hold-auto-release: $log is unreadable" >&2; exit 1; }

rows=$(jq -Rr '
    (fromjson? // empty) | select(type == "object")
    | select((.event == "hold" or .event == "hold-release") and .result == "moved" and (.key | type == "string"))
    | [.key, .event, (.kind // ""), (.until // "")] | @tsv' "$log") || {
    echo "hold-auto-release: could not read $log" >&2
    exit 1
}
expired=$(printf '%s\n' "$rows" | awk -F'\t' -v today="$today" '
    NF >= 2 { ev[$1] = $2; kind[$1] = $3; until[$1] = $4; if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } }
    END { for (i = 1; i <= n; i++) { k = order[i]
        if (ev[k] == "hold" && kind[k] == "date" && until[k] ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ && until[k] < today) print k } }')
[ -n "$expired" ] || exit 0

holdcmd="${HOLD_AUTO_RELEASE_HOLD_CMD:-bash $HERE/ticket-hold.sh}"
total=0 ok=0 okkeys="" badkeys=""
while IFS= read -r key; do
    [[ "$key" =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+$ ]] || continue
    total=$((total + 1))
    # shellcheck disable=SC2086  # the seam is a command line
    if $holdcmd "$key" --release --owner hold-expiry >/dev/null; then
        ok=$((ok + 1))
        okkeys="${okkeys:+$okkeys,}$key"
    else
        echo "hold-auto-release: WARN $key: the release failed; the hold stands and is retried next run" >&2
        badkeys="${badkeys:+$badkeys,}$key"
    fi
done <<<"$expired"
[ "$total" -gt 0 ] || exit 0
echo "hold-auto-release=$ok/$total${okkeys:+ released=$okkeys}${badkeys:+ failed=$badkeys}"
[ -z "$badkeys" ]
