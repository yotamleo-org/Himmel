#!/usr/bin/env bash
# scripts/where-are-we/statusline.sh — himmel statusLine.command.
# Composes the VENDORED base bar (scripts/statusline/bin/statusline.sh — left
# byte-for-byte UNTOUCHED, so no re-vendor obligation against the upstream fork)
# with ONE where-are-we line (statusline-segment.sh), gated by HIMMEL_WHERE_ARE_WE.
#
# Not a parallel status line: it runs the exact vendored script for the base bar
# and only appends a line. Gate default ON (opt-out): an explicit
# falsy HIMMEL_WHERE_ARE_WE (0|false|off|no) suppresses the segment → adds ZERO
# bytes beyond the base; unset/empty → segment renders.
#
# Fail-open: a missing/erroring base or segment never errors the bar. BOTH the
# base and the segment are `timeout`-bounded so a hung child (e.g. a
# stalled network read in the base) degrades to nothing-extra rather than
# freezing the render or orphaning this wrapper.
#
# Test seams: HIMMEL_STATUSLINE_BASE / HIMMEL_STATUSLINE_SEGMENT override the
#   composed script paths so the wrapper is testable without the live base
#   (which reads live rate-limits) or a real node spawn.
set -uo pipefail

SD="$(cd "$(dirname "$0")" && pwd)"
BASE="${HIMMEL_STATUSLINE_BASE:-$SD/../statusline/bin/statusline.sh}"
SEG="${HIMMEL_STATUSLINE_SEGMENT:-$SD/statusline-segment.sh}"

input="$(cat 2>/dev/null || true)"

_to=""
if command -v timeout >/dev/null 2>&1; then _to="timeout"
elif command -v gtimeout >/dev/null 2>&1; then _to="gtimeout"; fi

if [ -n "$_to" ]; then
    base="$(printf '%s' "$input" | "$_to" -k 2 "${HIMMEL_STATUSLINE_BASE_TIMEOUT:-10}" bash "$BASE" 2>/dev/null || true)"
else
    base="$(printf '%s' "$input" | bash "$BASE" 2>/dev/null || true)"
fi
base="${base%$'\n'}"
printf '%s' "$base"

_enabled() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

if _enabled "${HIMMEL_WHERE_ARE_WE:-}"; then
    extra=""
    if [ -n "$_to" ]; then
        extra="$(printf '%s' "$input" | "$_to" "${HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT:-5}" bash "$SEG" 2>/dev/null || true)"
    else
        extra="$(printf '%s' "$input" | bash "$SEG" 2>/dev/null || true)"
    fi
    [ -n "$extra" ] && printf '\n%s' "$extra"
fi

exit 0
