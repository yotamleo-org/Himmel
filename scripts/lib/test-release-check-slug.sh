#!/usr/bin/env bash
# scripts/lib/test-release-check-slug.sh - the release check asks the CURRENT
# upstream, not the pre-move slug: release-check.sh's fixed API and page URLs
# both name yotamleo-org/Himmel. Static: it sources the file, nothing is fetched.
# shellcheck disable=SC2015  # A && B || C: both branches only print and count
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/release-check.sh"
UPSTREAM_SLUG='yotamleo-org/Himmel'
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

# shellcheck source=release-check.sh
. "$LIB"

api_slug="${HIMMEL_RELEASES_API#https://api.github.com/repos/}"; api_slug="${api_slug%/releases/latest}"
page_slug="${HIMMEL_RELEASES_PAGE#https://github.com/}"; page_slug="${page_slug%/releases}"
check "the API URL's slug is the current upstream" "$api_slug" "$UPSTREAM_SLUG"
check "the API URL is the fixed releases/latest endpoint" "$HIMMEL_RELEASES_API" "https://api.github.com/repos/$UPSTREAM_SLUG/releases/latest"
check "the releases page's slug is the current upstream" "$page_slug" "$UPSTREAM_SLUG"
check "no pre-move slug left in release-check.sh" "$(grep -ci 'yotamleo/Himmel' "$LIB")" "0"

[ "$fails" -eq 0 ] && echo "PASS: test-release-check-slug" || echo "FAIL: test-release-check-slug ($fails)"
[ "$fails" -eq 0 ]
