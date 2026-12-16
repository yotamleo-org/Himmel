#!/usr/bin/env bash
# scripts/lib/portable-time.sh — SOURCED. File-time helpers that run on GNU and BSD userlands.
#
#   portable_mtime FILE            print FILE's mtime as epoch seconds (0 when unreadable)
#   portable_touch_ago MIN FILE... set each FILE's mtime to MIN minutes ago (creates a missing file)
#
# GNU `stat -c %Y` / `touch -d '2 hours ago'` do not exist on stock macOS (BSD `stat -f %m`,
# `touch -t`). Both helpers try the GNU form first, then the BSD form.
#
# bash 3.2-safe; idempotent.

portable_mtime() {
    stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0  # gnu-ok: GNU -c paired with BSD -f on this line  # swallow-ok: an unreadable file reads as epoch 0 (oldest)
}

portable_touch_ago() {
    local min="$1" epoch stamp
    shift
    case "$min" in ''|*[!0-9]*) echo "portable_touch_ago: minutes must be a non-negative integer: '$min'" >&2; return 2 ;; esac
    epoch=$(( $(date +%s) - 10#$min * 60 ))
    stamp="$(date -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null)" || return 1  # gnu-ok: GNU -d paired with BSD -r on this line
    [ -n "$stamp" ] || return 1
    touch -t "$stamp" "$@"
}
