#!/usr/bin/env bash
# scripts/lib/portable-time.sh — SOURCED. File-time helpers that run on GNU and BSD userlands.

portable_mtime() {
    local out=""
    case "$(uname -s)" in
        Darwin|*BSD*) out="$(stat -f %m -- "$1" 2>/dev/null)" || out="" ;;  # swallow-ok: an unreadable file reads as epoch 0 (oldest)
        *) out="$(stat -c %Y -- "$1" 2>/dev/null)" || out="" ;;  # gnu-ok: GNU -c, BSD -f in the arm above  # swallow-ok: an unreadable file reads as epoch 0 (oldest)
    esac
    case "$out" in ''|*[!0-9]*) echo 0 ;; *) echo "$out" ;; esac
}

portable_touch_ago() {
    local min="$1" epoch stamp
    shift
    case "$min" in ''|*[!0-9]*) echo "portable_touch_ago: minutes must be a non-negative integer: '$min'" >&2; return 2 ;; esac
    epoch=$(( $(date +%s) - 10#$min * 60 ))
    stamp="$(date -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null)" || return 1  # gnu-ok: GNU -d paired with BSD -r on this line
    [ -n "$stamp" ] || return 1
    touch -t "$stamp" -- "$@"
}
