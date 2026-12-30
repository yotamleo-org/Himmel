#!/usr/bin/env bash
# worker-tail-status.sh — the ONE marker-bullet parser.
#
# tick.sh's tails= and close-wrapped-worker.sh's WRAPPED gate both read a worker
# doc's newest status bullet; before this file they used two different
# regexes, and close-wrapped-worker.sh's cruder one refused a `WRAPPED:` bullet
# (colon-suffixed) that tick.sh correctly accepted as WRAPPED. One parser,
# sourced by both, so they can never drift apart again.
#
# A worker's tails= status is the marker its newest
# status bullet STARTS with. The vocabulary (docs/handover/worker-preface.md -- change
# the two together) is LIVE / FINDING / RESOLVED / READY / BLOCKED / HALTED / WRAPPED, plus
# PARKED-USAGE (old name PARKED-BANK) / RESUMED (a worker told PARK-BANK writes it and stops until
# RESUME; before this a parked tail was invisible and the chief read the earlier LIVE).
# RESOLVED retires a FINDING the chief has answered: without it FINDING stayed
# the newest marker for the whole window the worker spent doing the authorised work.
# A status bullet is `- [HH:MM] <MARKER> ...` (a bold `**MARKER**` also reads). The
# status is that leading token, never a word further into the text: taking
# the highest-precedence marker anywhere in the bullet would make `- 23:47 LIVE --
# ... not a FINDING ...` read FINDING and the board would ask the chief for a ruling
# the worker never requested. A marker is a whole word (FINDINGS / UNRESOLVED are not
# markers). A bullet that does not start with one carries no status and is skipped:
# SHIPPED / MERGED are deliberately NOT markers -- a worker between GREEN and READY
# reports LIVE.
#
# WRAPPED is the one exception, and only when the FINAL
# bullet has no leading marker of its own (so it would otherwise be invisible)
# -- it is the wrap signal a worker never gets a second
# chance to send (the window closes right after), so a bullet like
# `- 10:15 Released lock \`tok\`, appended the WRAPPED bullet, ending turn`
# still reads WRAPPED instead of falling through to the last bullet that DID
# lead with a marker. A bullet whose leading token IS a recognized marker
# keeps that rule untouched: `- 23:47 LIVE -- was BLOCKED, then
# WRAPPED nothing` still reads LIVE, never WRAPPED, because LIVE already
# leads it. And an earlier bullet mentioning the word (a FINDING asking
# whether to wait for WRAPPED, say) is never retroactively promoted -- only
# the truly last bullet of what is read (the Results section and the rulings sections after it, or the whole doc when it has no Results section) is checked this way.
#
# worker_terminal_tail <tail marker> <lock state: free|held> is the ONE rule for "this worker is finished"
# (exit 0): a WRAPPED tail, or a HALTED tail while the queue lock is free (the chief halted the worker and
# it stopped without a WRAPPED line). A HALTED tail with the lock held is a worker still winding down, and
# every other marker (a LIVE after the halt too) is a worker still going.
#
# Source this file; it defines functions, runs nothing. Bash 3.2-compatible.

# worker_doc_lines <doc>: the doc without the headings inside closed code fences. Bullets always stay, and a
# fence that is never closed is plain text, so no fence can hide a status. The closer reads through it too.
worker_doc_lines() {
    local doc line mark i j n=0 close=-1 fre='^ {0,3}(`{3,}|~{3,})(.*)$'
    local -a all
    doc=$(< "$1") || return 1  # read-sink-ok: caller-supplied worker document, read-only
    case $doc in *'```'*|*'~~~'*) ;; *) printf '%s\n' "$doc"; return 0 ;; esac
    while IFS= read -r line; do all[n]=$line; n=$((n + 1)); done <<< "$doc"
    for ((i = 0; i < n; i++)); do
        line=${all[i]}
        if [ "$i" -lt "$close" ]; then
            case $line in '## '*) continue ;; esac
        elif [ "$i" -gt "$close" ] && [[ $line =~ $fre ]]; then
            mark=${BASH_REMATCH[1]}
            if [[ $mark == '`'* && ${BASH_REMATCH[2]} == *'`'* ]]; then mark=''; fi
            for ((j = i + 1; j < n; j++)); do
                [ -n "$mark" ] || break
                if [[ ${all[j]} =~ $fre ]] && [[ ${BASH_REMATCH[1]} == "$mark"* ]] && [[ ${BASH_REMATCH[2]} != *[![:space:]]* ]]; then
                    close=$j; break
                fi
            done
        fi
        printf '%s\n' "$line"
    done
}

# worker_status_lines <doc> [whole]: the Results section and the rulings sections after it, or the whole doc when it has no
# Results or on "whole", which worker_tail_status passes on.
worker_status_lines() {
    local doc line scope seen=0 res='^## Results([[:space:]]|$)' rul='^## (Chief|Console) Rulings([[:space:]]|$)'  # old-term-ok
    doc=$(worker_doc_lines "$1") || return 1
    [ "${2-}" != whole ] || { printf '%s\n' "$doc"; return 0; }
    case $'\n'$doc$'\n' in *$'\n## Results'[[:space:]]*) ;; *) printf '%s\n' "$doc"; return 0 ;; esac
    while IFS= read -r line; do
        case $line in
            '## '*)
                scope=0
                if [[ $line =~ $res ]]; then seen=1; scope=1
                elif [[ $line =~ $rul ]]; then scope=$seen; fi ;;
            *) [ "${scope:-0}" = 0 ] || printf '%s\n' "$line" ;;
        esac
    done <<< "$doc"
}

worker_tail_status() {
    local marker_re='^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-BANK|PARKED-USAGE|RESUMED)([^A-Za-z0-9_].*)?$'
    local wrap_re='(^|[^A-Za-z0-9_])WRAPPED([^A-Za-z0-9_]|$)'
    local line lines final='' final_marker='' marker='' nocase=0
    [ -f "$1" ] && [ -r "$1" ] || return 0
    ! shopt -q nocasematch || nocase=1
    shopt -u nocasematch
    if lines=$(worker_status_lines "$1" "${2-}" 2>/dev/null); then
        while IFS= read -r line; do
            case "$line" in '- '*) ;; *) continue ;; esac
            final="$line"
            final_marker=''
            if [[ $line =~ $marker_re ]]; then
                final_marker="${BASH_REMATCH[3]}"
                marker="$final_marker"
            fi
        done <<< "$lines"
    fi
    if [ -z "$final_marker" ] && [[ $final =~ $wrap_re ]]; then
        marker=WRAPPED
    fi
    [ "$nocase" = 0 ] || shopt -s nocasematch
    printf '%s' "$marker"
}

worker_terminal_tail() {
    case "$1:$2" in
        WRAPPED:free|WRAPPED:held|HALTED:free) return 0 ;;
    esac
    return 1
}

worker_actionable_status() {
    worker_status_lines "$1" 2>/dev/null | sed -nE '/^- /p' | awk '
        match($0, /^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?(READY|BLOCKED|FINDING|MERGED)([^A-Za-z0-9_]|$)/) {
            s = substr($0, RSTART, RLENGTH)
            sub(/^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?/, "", s)
            sub(/[^A-Za-z0-9_]$/, "", s)
            m = s; n++
        }
        END { if (n) printf "%s#%d", m, n }'
}

worker_actionable_bullet() {
    worker_status_lines "$1" 2>/dev/null | sed -nE '/^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?(READY|BLOCKED|FINDING|MERGED)([^A-Za-z0-9_].*)?$/p' | tail -n 1
}
