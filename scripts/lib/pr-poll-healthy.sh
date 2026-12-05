#!/usr/bin/env bash
# scripts/lib/pr-poll-healthy.sh - is the station PR poller healthy for a repo (and PR)?
#
# Usage: pr-poll-healthy.sh <owner/name> [<pr> [<inbox>]]
# rc 0 healthy, rc 1 not healthy, rc 2 usage. With <pr>, a healthy run prints `head=<sha>`: the head the poller last saw.
# Healthy only when all hold:
#   1. <state dir>/enabled exists (a static opt-in flag; only pr-transition-poll.mjs --enable/--disable writes it)
#   2. heartbeat.json "ts" is younger than 3 x its own "cadence_s"
#   3. <owner/name> is in heartbeat.json "repos"
#   4. with <pr>: that PR is in state.json's open set for <owner/name>
#   5. with <inbox>: the poller routes that PR to the active native-waiter chief whose inbox is <inbox>
#      (state.json's "routed" id and "routed_epoch", looked up in <cp dir>/chief-target.json; a replaced chief
#      of the same id has a new epoch and does not inherit the route)
# An unreadable or unparsable flag, heartbeat or state is not healthy: every caller falls back to
# its behaviour from before the poller existed. Read-only; writes nothing.
# Env seams: PR_POLL_STATE_DIR (default ~/.himmel/state/pr-poll), CP_STATE_DIR (default ~/.himmel/state/cp),
# PR_POLL_NOW (epoch seconds, tests).
# Platform: bash 3.2+, jq.
set -u
case "$#" in 1|2|3) ;; *) echo "usage: pr-poll-healthy.sh <owner/name> [<pr> [<inbox>]]" >&2; exit 2 ;; esac
nwo="$1"; pr="${2:-}"; inbox="${3:-}"
[ -z "$inbox" ] || [ -n "$pr" ] || { echo "pr-poll-healthy: an inbox needs a PR" >&2; exit 2; }
case "$nwo" in ''|*[!A-Za-z0-9._/-]*|/*|*/|*//*|*/*/*) echo "pr-poll-healthy: bad repo '$nwo'" >&2; exit 2 ;; esac
case "$nwo" in */*) ;; *) echo "pr-poll-healthy: bad repo '$nwo'" >&2; exit 2 ;; esac
case "$pr" in *[!0-9]*) echo "pr-poll-healthy: bad PR '$pr'" >&2; exit 2 ;; esac
dir="${PR_POLL_STATE_DIR:-$HOME/.himmel/state/pr-poll}"
now="${PR_POLL_NOW:-$(date +%s)}"
command -v jq >/dev/null 2>&1 || exit 1

[ -f "$dir/enabled" ] || exit 1
fresh="$(jq -r --arg nwo "$nwo" --argjson now "$now" '
    if (.ts | type) == "number" and (.cadence_s | type) == "number" and .cadence_s > 0
       and ($now - .ts) < 3 * .cadence_s
       and ((.repos // []) | map(ascii_downcase) | index($nwo | ascii_downcase)) != null
    then "ok" else "no" end' "$dir/heartbeat.json" 2>/dev/null)" || exit 1  # swallow-ok: an unreadable heartbeat is not healthy, which is exit 1
[ "$fresh" = ok ] || exit 1
[ -z "$pr" ] && exit 0
info="$(jq -r --arg nwo "$nwo" --arg pr "$((10#$pr))" '
    ((.open // {}) | to_entries | map(select(.key | ascii_downcase == ($nwo | ascii_downcase))) | .[0].value // {}) as $o
    | if ($o | has($pr)) and ($o[$pr].truncated != true) then ["ok", (($o[$pr].routed // "-") | tostring), (($o[$pr].routed_epoch // "-") | tostring), (($o[$pr].head // "-") | tostring)] | join(" ") else "no" end' "$dir/state.json" 2>/dev/null)" || exit 1  # swallow-ok: an unreadable state is not healthy, which is exit 1
read -r in_set routed repoch head <<EOT
$info
EOT
[ "$in_set" = ok ] || exit 1
if [ -n "$inbox" ]; then
    [ "$routed" != - ] && [ "$repoch" != - ] || exit 1
    jq -e --arg id "$routed" --arg i "$inbox" --arg e "$repoch" '.chiefs[$id] | .mode == "native-waiter" and .state == "active" and .inbox == $i and (.epoch | tostring) == $e' "${CP_STATE_DIR:-$HOME/.himmel/state/cp}/chief-target.json" >/dev/null 2>&1 || exit 1  # swallow-ok: an unreadable registry is not routed to this inbox, which is exit 1
fi
[ "$head" = - ] || printf 'head=%s\n' "$head"
exit 0
