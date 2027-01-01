#!/usr/bin/env bash
# residual-lines.sh - sourced by write-verdict.sh, verdict-go.sh and worker-event.sh: the one test for an unfiled residual.
# A line is filed when it carries a HIMMEL-<n> key or `no-ticket: <reason>`.

unfiled_residual_section_lines() {
    awk '
    { sub(/\r$/, "") }
    function lead(s) { gsub(/^[ \t]*(#+[ \t]+)?(\*\*)?/, "", s); gsub(/(\*\*)?[ \t]*:?(\*\*)?[ \t]*$/, "", s); return tolower(s) }
    tolower($0) ~ /^[ \t]*([-*+][ \t]+)?residuals?:[ \t]*[^ \t]/ {
        if ($0 !~ /HIMMEL-[0-9]+/ && $0 !~ /no-ticket:[ \t]*[^ \t]/) print
        next
    }
    /^#+[ \t]/ || /^\*\*.*\*\*:?[ \t]*$/ || /^[A-Za-z-]+:[ \t]*$/ {
        l = lead($0); sec = (l ~ /^(non-blocking|follow-ups?|residuals?)$/); items = 0; next
    }
    sec && /^[ \t]*$/ { next }
    sec && /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/ {
        items = 1
        if ($0 !~ /HIMMEL-[0-9]+/ && $0 !~ /no-ticket:[ \t]*[^ \t]/) print
        next
    }
    sec && items && /^[^ \t]/ { sec = 0 }' "$1"
}

filed_residual_keys() {
    awk '
    { sub(/\r$/, "") }
    function lead(s) { gsub(/^[ \t]*(#+[ \t]+)?(\*\*)?/, "", s); gsub(/(\*\*)?[ \t]*:?(\*\*)?[ \t]*$/, "", s); return tolower(s) }
    function keys(s,   k) { if (match(s, /HIMMEL-[0-9]+/)) { k = substr(s, RSTART, RLENGTH); if (!(k in seen)) { seen[k] = 1; print k } } }
    tolower($0) ~ /^[ \t]*([-*+][ \t]+)?residuals?:[ \t]*[^ \t]/ { keys($0); next }
    /^#+[ \t]/ || /^\*\*.*\*\*:?[ \t]*$/ || /^[A-Za-z-]+:[ \t]*$/ {
        l = lead($0); sec = (l ~ /^(non-blocking|follow-ups?|residuals?)$/); items = 0; next
    }
    sec && /^[ \t]*$/ { next }
    sec && /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/ { items = 1; keys($0); next }
    sec && items && /^[^ \t]/ { sec = 0 }' "$1"
}

unfiled_residual_mention_lines() {
    awk '
    { sub(/\r$/, "") }
    {
        l = tolower($0)
        gsub(/(^|[^a-z])(no|none|nothing|zero)[ \t]+((further|more|other|remaining|open|outstanding|known|new)[ \t]+)?(deferred|follow-?ups?|residuals?)([ \t,]+(or|and)[ \t]+(deferred|follow-?ups?|residuals?))*/, " ", l)
    }
    l ~ /(deferred|follow-?ups?|residuals?)/ {
        if ($0 !~ /HIMMEL-[0-9]+/ && $0 !~ /no-ticket:[ \t]*[^ \t]/) print
    }' "$1"
}
