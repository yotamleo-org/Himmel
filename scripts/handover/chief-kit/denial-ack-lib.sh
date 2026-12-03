#!/usr/bin/env bash
# denial-ack-lib.sh — Sourced by chief-wait.sh (writes a
# page record when it pages a denial), ack-denial.sh (writes an ack record) and
# headed-arm-worker.sh (refuses a re-dispatch while a page is un-acked). Never
# executed directly. bash 3.2-safe.
#
# Records live in ONE directory, ${HIMMEL_DENIAL_ACK_DIR:-~/.himmel/state/denial-acks}
# (dir 0700, files 0600), files per worker key:
#   <key>.page        written by chief-wait.sh when it pages a SHIP-STEP/PAUSE-RISK rise
#   <key>.ack         written by ack-denial.sh when the operator has looked
#   <key>.<ts>.wack   written once by chief-wait.sh (by=waiter-progress) for the page of that
#                     ts when every denial behind it was "Classifier unavailable" and the
#                     worker committed after it; it never touches .ack. The same record with
#                     by=waiter-no-session retires a page whose worktree slug has no live
#                     process holding it (the session is gone)
# All are `name=value` lines: leg=, count=, class=, ts= (epoch seconds), [win= | by=].
#
# The records hold the worker label, count and class ONLY -- exactly what the
# Telegram page carries. Nothing here reads the classifier-denial log (its
# command and reason fields stay on the host, in the four files the reader-pin
# test allows); the class arrives from tick.sh's `denials=` field via
# chief-wait.sh, which is the only writer of a page record.
#
# A worker is un-acked when its .page ts is newer than its .ack ts (or no .ack exists), its
# <key>.<ts>.wack is absent or stores another ts, and the page class is SHIP-STEP or PAUSE-RISK. Every reader
# FAILS OPEN: a missing dir, a missing or garbled page record or a non-numeric page ts = not
# un-acked; a missing or garbled ack record counts as no ack.
#

# shellcheck source=../../lib/prim.sh
. "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../../lib/prim.sh" || return 1

denial_ack_dir() { printf '%s' "${HIMMEL_DENIAL_ACK_DIR:-$HOME/.himmel/state/denial-acks}"; }

# denial_key <label>: a filename-safe key. Path separators and anything outside
# [A-Za-z0-9._#+-] become `_`, so a hostile label can never leave the dir; an
# empty or all-dots result (`.`, `..`) is refused (rc 1).
denial_key() {
    local k
    k="$(printf '%s' "$1" | tr -c 'A-Za-z0-9._#+-' '_' | cut -c1-120)"
    [ -n "$(printf '%s' "$k" | tr -d '.')" ] || return 1
    printf '%s' "$k"
}

# denial_doc_label <handover-doc>: the worker's worktree slug from the doc's
# frontmatter `resume_cwd:` (the segment after /worktrees/, else the cwd's
# basename). rc 1 when the doc is unreadable or names no resume_cwd.
denial_doc_label() {
    local cwd
    [ -r "$1" ] || return 1
    cwd="$(awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } /^resume_cwd:/ { sub(/^resume_cwd:[[:space:]]*/, ""); print; exit }' "$1" 2>/dev/null)"
    cwd="${cwd%\"}"; cwd="${cwd#\"}"; cwd="${cwd%/}"
    [ -n "$cwd" ] || return 1
    case "$cwd" in
        */worktrees/*) cwd="${cwd#*/worktrees/}"; printf '%s' "${cwd%%/*}" ;;
        *) printf '%s' "${cwd##*/}" ;;
    esac
}

# denial_field <file> <name>: the first `name=` value in a record.
denial_field() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

# denial_record_write <file> <label> <count> <class> <ts> [name=value]: atomic, 0600 file in
# a 0700 dir; the extra line is written only when given. rc 1 when the dir or file cannot be written.
denial_record_write() {
    local dir
    dir="$(dirname "$1")"
    # Created 0700; an existing dir is left as the operator set it.
    [ -d "$dir" ] || { ( umask 077; mkdir -p "$dir" ) 2>/dev/null && chmod 700 "$dir" 2>/dev/null; } || return 1
    { printf 'leg=%s\ncount=%s\nclass=%s\nts=%s\n' "$2" "$3" "$4" "$5"; [ -z "${6:-}" ] || printf '%s\n' "$6"; } | atomic_write "$1" 2>/dev/null
}

denial_rec_field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
denial_waiter_ack() {
    local d rec wk by="${3:-waiter-progress}"
    d="$(denial_ack_dir)"; wk="$d/$1.$2.wack"
    rec="$(cat "$d/$1.page" 2>/dev/null)" || return 1
    [ "$(denial_rec_field "$rec" ts)" = "$2" ] || return 1
    [ "$(denial_field "$wk" ts)" != "$2" ] || return 0
    denial_record_write "$wk" "$1" "$(denial_rec_field "$rec" count)" "$(denial_rec_field "$rec" class)" "$2" "by=$by"
}

# denial_page_write <label> <count> <class> [name=value]: record that a page was sent (or
# attempted) for this rise. rc 1 on any write failure; callers ignore it.
denial_page_write() {
    local key
    key="$(denial_key "$1")" || return 1
    denial_record_write "$(denial_ack_dir)/$key.page" "$key" "$2" "$3" "$(date +%s)" "${4:-}"
}

# denial_unacked <key>: rc 0 (and prints "<class> <count>") only when a
# SHIP-STEP/PAUSE-RISK page record is newer than the key's latest ack.
denial_unacked() {
    local d pg ak class count pts ats
    d="$(denial_ack_dir)"; pg="$d/$1.page"
    [ -r "$pg" ] || return 1
    class="$(denial_field "$pg" class)"
    case "$class" in SHIP-STEP|PAUSE-RISK) ;; *) return 1 ;; esac
    pts="$(denial_field "$pg" ts)"
    case "$pts" in ''|*[!0-9]*) return 1 ;; esac
    count="$(denial_field "$pg" count)"
    [ "$(denial_field "$d/$1.$pts.wack" ts)" != "$pts" ] || return 1
    ak="$d/$1.ack"
    if [ -r "$ak" ]; then
        ats="$(denial_field "$ak" ts)"
        case "$ats" in ''|*[!0-9]*) ats=0 ;; esac
        [ "$ats" -ge "$pts" ] && return 1
    fi
    printf '%s %s' "$class" "${count:-?}"
}

denial_stuck_claim() {
    local f
    f="$(denial_ack_dir)/$1.$2.stuck"
    [ ! -e "$f" ] || return 1
    ( set -C; : > "$f" ) 2>/dev/null || [ ! -e "$f" ]
}

denial_stuck_cutover() {
    local f t=""
    f="$(denial_ack_dir)/.stuck-cutover"
    [ ! -r "$f" ] || t="$(sed -n 1p "$f")"
    case "$t" in
        ''|*[!0-9]*)
            rm -f "$f"
            date +%s | atomic_write "$f.$$" 2>/dev/null
            ln "$f.$$" "$f" 2>/dev/null
            rm -f "$f.$$"
            ;;
    esac
    [ ! -r "$f" ] || sed -n 1p "$f"
}
