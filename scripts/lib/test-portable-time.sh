#!/usr/bin/env bash
# test-portable-time.sh — portable_mtime / portable_touch_ago on GNU and BSD userlands.
# Run: bash scripts/lib/test-portable-time.sh
# Promise: the file-time helpers break silent-go-merge on stock macOS if they stop working on either userland.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=./portable-time.sh
. "$HERE/portable-time.sh"

fails=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi; }
within() { # name actual want tolerance
    local d=$(( $2 - $3 )); [ "$d" -lt 0 ] && d=$(( -d ))
    if [ "$d" -le "$4" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want ~$3 got $2)"; fails=$((fails + 1)); fi
}

_tmp="${TMPDIR:-/tmp}"; _tmp="${_tmp%/}"
WORK="$(mktemp -d "$_tmp/portable-time-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

now="$(date +%s)"
: > "$WORK/a"
within "mtime of a fresh file is now" "$(portable_mtime "$WORK/a")" "$now" 5
portable_touch_ago 90 "$WORK/a"
within "touch_ago 90 sets mtime 90 minutes back" "$(portable_mtime "$WORK/a")" $(( now - 5400 )) 5
portable_touch_ago 0 "$WORK/a" "$WORK/b"
within "touch_ago 0 on two files, one new (a)" "$(portable_mtime "$WORK/a")" "$now" 5
within "touch_ago 0 on two files, one new (b)" "$(portable_mtime "$WORK/b")" "$now" 5
check "mtime of a missing file is 0" "0" "$(portable_mtime "$WORK/none")"
portable_touch_ago x "$WORK/a" 2>/dev/null; check "non-numeric minutes is refused (rc 2)" "2" "$?"

if [ "$fails" -eq 0 ]; then echo "test-portable-time: all passed"; else echo "test-portable-time: $fails failed"; exit 1; fi
