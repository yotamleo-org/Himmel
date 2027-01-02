#!/usr/bin/env bash
# scripts/handover/chief-kit/go-deliver.sh - SOURCED, never run: a worker's token and its live session,
# for relay-batch.sh, ticket-hold.sh and chief.sh.
#
#   gd_token_usable <token>                       dash-joined parts, never NONCE-UNKNOWN
#   gd_brief_token <worker doc>                   the first backticked value of the last
#                                                 `> **RETASK:**` line above `## Results`
#   gd_census [<census script>]                   the live-session census rows, comment lines dropped,
#                                                 bounded at 10 s
#   gd_session <worker doc> <census rows>         sets GD_SESSION, GD_HITS, GD_CANDS (stem first)
#
# The library reads no seam variable: a caller passes its own census script.
# Loading fails (rc 1) when close-facts.sh cannot be sourced.
# Platform guard: bash 3.2+.
# shellcheck disable=SC2034  # GD_SESSION, GD_HITS and GD_CANDS are read by the callers

_GD_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
# shellcheck source=scripts/handover/chief-kit/close-facts.sh
# shellcheck disable=SC1091
. "$_GD_HERE/close-facts.sh" || return 1
_GD_TIMEOUT=""
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
if . "$_GD_HERE/../../lib/timeout-bin.sh" 2>/dev/null; then _GD_TIMEOUT="${_TIMEOUT_BIN:-}"; fi
_GD_CENSUS_LIB="$_GD_HERE/../../lanes/lib/claude-sessions.sh"

gd_token_usable() { [[ ${1:-} =~ ^[A-Za-z0-9]+(-[A-Za-z0-9._]+)+$ ]] && [ "$1" != NONCE-UNKNOWN ]; }

# shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
gd_brief_token() {
    awk '/^## Results/ { exit } /^> \*\*RETASK:\*\*/ { l = $0 } END { print l }' "$1" 2>/dev/null \
        | grep -oE '`[^`]*`' | head -n 1 | tr -d '`'
}

gd_census() {
    local out
    if [ -n "${1:-}" ]; then
        out=$(${_GD_TIMEOUT:+"$_GD_TIMEOUT" -k 2 10} bash "$1" 2>/dev/null) || out=""  # swallow-ok: a failed, cut or incomplete census reads as no live session, so a second match is never ruled out on partial rows
    else
        # shellcheck disable=SC2016  # $1 is the child shell's argument
        out=$(${_GD_TIMEOUT:+"$_GD_TIMEOUT" -k 2 10} bash -c '. "$1" 2>/dev/null || exit 1; claude_sessions' _ "$_GD_CENSUS_LIB" 2>/dev/null) || out=""  # swallow-ok: as above
    fi
    printf '%s\n' "$out" | grep -v '^#' || true  # swallow-ok: no rows is an empty census
}

gd_session() {
    local stem names cname _cpid _crest dlabel clabel back
    stem="$(basename "$1" .md)"
    names="$(worker_identity "$1")"; names="${names#*$'\t'}"
    GD_CANDS=",$stem,$names,"
    GD_HITS=0; GD_SESSION=""
    while IFS=$'\t' read -r _cpid cname _crest; do
        [ -n "$cname" ] || continue
        case "$GD_CANDS" in *",$cname,"*) GD_HITS=$((GD_HITS + 1)); GD_SESSION="$cname" ;; esac
    done <<< "$2"
    [ "$GD_HITS" -eq 0 ] || return 0
    dlabel="$(worker_label "$1")"
    [[ $dlabel =~ ^N[0-9]+$ ]] || return 0
    while IFS=$'\t' read -r _cpid cname _crest; do
        [ -n "$cname" ] || continue
        clabel="$(worker_label "$cname")"
        [[ $clabel =~ ^${dlabel}[a-z]+$ ]] || continue
        back="$(printf '%s' "$cname" | sed -E "s/-${clabel}(-|\$)/-${dlabel}\\1/")"
        case "$GD_CANDS" in *",$back,"*) GD_HITS=$((GD_HITS + 1)); GD_SESSION="$cname" ;; esac
    done <<< "$2"
    return 0
}
