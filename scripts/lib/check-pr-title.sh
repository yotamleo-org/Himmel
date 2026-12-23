#!/usr/bin/env bash
# scripts/lib/check-pr-title.sh
#
# WHY. The squash merge makes the PR TITLE main's commit subject, but no gate
# checked the title itself: check-commit-msg.sh runs at author time on local
# COMMITS, and the CI commit-message check re-lints the same commit RANGE — neither
# ever looks at the title a worker typed into worker-pr-open.sh's title file. On
# 2026-09-25, 4 of 5 worker PRs opened with a type-less title even though every
# commit in the branch was conventional.
#
# This validates a title string against the EXACT SAME conventional-commit +
# ticket regex check-commit-msg.sh enforces, by invoking that script on a
# synthesized one-line message — the same reuse check-commit-range.sh already
# uses for a commit range (scripts/ci/check-commit-range.sh). The regex stays
# in ONE place (check-commit-msg.sh); worker-pr-open.sh, the CI commit-message check
# and merge-on-green.sh all call through this wrapper instead of re-deriving
# it.
#
# Usage: check-pr-title.sh <title>
# Exit: 0 = title passes; 1 = fails (check-commit-msg.sh's own rejection,
#       plus a usage line naming the expected shape); 2 = bad invocation.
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

if ! OUT=$(bash "$CHECK_MSG" ${ticket_args[@]+"${ticket_args[@]}"} "$TMP" 2>&1); then
    echo "check-pr-title: PR title fails the conventional-commit + ticket gate:" >&2
    printf '%s\n' "$OUT" >&2
    echo "  Got title: ${TITLE}" >&2
    echo "  Required shape: type(scope): [TICKET-ID] subject  (e.g. fix(x): [PROJ-123] foo)" >&2
    exit 1
fi
exit 0
