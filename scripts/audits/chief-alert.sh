#!/usr/bin/env bash
# Sender for cadence-alert.sh, and for chief-news.py with the text on stdin ("-"). The same primary T3 inbox as station-checks.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/git-clean.sh
. "$root/scripts/lib/git-clean.sh" || exit 1
git_env_scrub
url="$(git -C "$root" remote get-url origin)" || exit 1
url="${url%/}"
slug="$(printf '%s' "$url" | sed -nE 's#^(https://([^@/]*@)?github\.com(:[0-9]+)?/|ssh://git@github\.com(:[0-9]+)?/|git@github\.com:)([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$#\5#p')"
slug="${slug%.git}"
[ -n "$slug" ] || exit 1
thread="$(jq -er --arg repo "$slug" '
    [.chiefs[] | select(.state == "active" and .mode == "t3" and .primary == true
        and (.nwo | ascii_downcase) == ($repo | ascii_downcase)) | .threadId]
    | select(length == 1) | .[0] | select(test("^[a-zA-Z0-9][a-zA-Z0-9:._%-]*$"))' "$HOME/.himmel/state/cp/chief-target.json")" || exit 1
send="${STATION_CHECK_SEND:-$root/scripts/t3/t3-send.sh}"
if [ -z "${STATION_CHECK_SEND:-}" ]; then
    bash "$root/scripts/lib/test-run-guard" check --quiet --real station-checks-send || exit 77
fi
text="$1"
[ "$text" != - ] || text="$(cat)"
key="$(printf '%s' "$text" | cksum | cut -d' ' -f1)" || exit 1
printf '%s\n' "$text" | bash "$send" --idempotency-key "station-audit-$key-$(date -u +%F)" --refuse-settled "$thread" - >/dev/null
