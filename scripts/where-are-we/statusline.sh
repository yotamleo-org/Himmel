#!/usr/bin/env bash
# scripts/where-are-we/statusline.sh — composes the vendored base status bar with the optional where-are-we segment.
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
    local v="${1:-}"
    case "${v//[[:space:]]/}" in
        0|[Ff][Aa][Ll][Ss][Ee]|[Oo][Ff][Ff]|[Nn][Oo]) return 1 ;;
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
