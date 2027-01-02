#!/usr/bin/env bash
# scripts/lib/check-pr-title.sh
# Exit: 0 title passes, 1 fails, 2 bad invocation.
set -uo pipefail

TITLE="${1:-}"
if [ -z "$TITLE" ]; then
    echo "Usage: check-pr-title.sh <title>" >&2
    exit 2
fi
case "$TITLE" in
    \#*)
        echo "check-pr-title: title must not be comment-only (a leading '#' is" >&2
        echo "stripped as a comment by check-commit-msg.sh, so it would pass" >&2
        echo "there with nothing left to validate)" >&2
        exit 1
        ;;
esac

if grep -Eq '^Revert ".+"$' <<< "$TITLE"; then
    exit 0
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_MSG="$HERE/../hooks/check-commit-msg.sh"
if [ ! -f "$CHECK_MSG" ]; then
    echo "check-pr-title: $CHECK_MSG not found" >&2
    exit 2
fi

# shellcheck source=scripts/lib/ticket-id-internal.sh
. "$HERE/ticket-id-internal.sh"
ticket_args=()
if ticket_id_author_is_external "${TICKET_ID_TRUSTED_AUTHOR:-}"; then
    ticket_args=(--ticket-optional)
fi

TMP="$(mktemp "${TMPDIR:-/tmp}/check-pr-title.XXXXXX")" || { echo "check-pr-title: mktemp failed" >&2; exit 2; }
trap 'rm -f "$TMP"' EXIT
printf '%s\n' "$TITLE" > "$TMP"

if ! OUT=$(bash "$CHECK_MSG" --pull-request ${ticket_args[@]+"${ticket_args[@]}"} "$TMP" 2>&1); then
    echo "check-pr-title: PR title fails the conventional-commit + ticket gate:" >&2
    printf '%s\n' "$OUT" >&2
    echo "  Got title: ${TITLE}" >&2
    echo "  Required shape: type(scope): [TICKET-ID] subject  (e.g. fix(x): [PROJ-123] foo)" >&2
    exit 1
fi
exit 0
