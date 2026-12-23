#!/usr/bin/env bash
# reply-readback.sh — an operator reply whose words point both ways is read back
# before the chief acts on it.
#
#   reply-readback.sh classify <text>                rc 0 mixed, rc 1 not
#   reply-readback.sh scan <inbox> <offset> <line>   a mixed `[telegram …]` inbox line is recorded once
#                                                    per inbox byte offset; prints its READ-BACK-OWED line
#   reply-readback.sh open <inbox>                   prints every mark not yet confirmed
#   reply-readback.sh check <inbox>...               rc 3 naming each open mark on stderr, rc 0 when none
#   reply-readback.sh confirm <inbox> <n> --words "<the operator's confirming words>"
#   reply-readback.sh gate [--inbox <file>]          check, on the chief inbox a gate resolves; rc 0 and silent when none
#
# gate resolves the inbox from --inbox, else HIMMEL_CHIEF_INBOX, else
# <BRIDGE_ROOT, default ~/.claude/handover/bridge>/consoles/<CHIEF_NAME>.md; a session with none of the three is not a chief.
#
# Exit: 0 ok (classify: mixed); 1 classify: not mixed, scan: the mark could not be
# recorded (its READ-BACK-OWED line still prints) or that line could not be printed,
# open: the mark file cannot be read, confirm: no open mark <n> or the confirmation
# cannot be written; 2 usage; 3 check or gate: a mark is open or its file cannot be read,
# and gate also: the resolver cannot load or CHIEF_NAME names no inbox.
set -u
LC_ALL=C
export LC_ALL

usage() {
    sed -n '5,11p' "$0" | sed 's/^# //' >&2
    exit 2
}

classify() {
    local t item first
    t="$(printf '%s' "$1" | sed "s/’/'/g" | tr '[:upper:]' '[:lower:]')"
    first="$(printf '%s\n' "$t" | awk 'NF { print $1; exit }')"
    printf '%s\n' "$first" | grep -Eq '^[0-9]{1,2}[.):]?$' || { classify_one "$t"; return; }
    while IFS= read -r item; do
        classify_one "$item" && return 0
    done < <(printf '%s\n' "$t" | awk '
        {
            for (i = 1; i <= NF; i++) {
                w = $i
                n = w; sub(/[.):]$/, "", n)
                if (n ~ /^[0-9][0-9]?$/ && (!started || n + 0 == expect)) {
                    if (started) print item
                    started = 1; expect = n + 1; item = ""
                } else item = item (item == "" ? "" : " ") w
            }
        }
        END { if (started) print item }
    ')
    return 1
}

classify_one() {
    local t="$1" words first lead=no
    words="$(printf '%s' "$t" | tr -c "a-z0-9'" ' ')"
    first="$(printf '%s\n' "$words" | awk '{ print $1 }')"
    case "$first" in
        yes|yeah|yep|yup|yea|ya|ok|okay|sure|correct) lead=yes ;;
        no|nope|nah) lead=no ;;
        *) return 1 ;;
    esac
    case "$t" in *'?'*) return 0 ;; esac
    case " $words " in *' we said '*|*' only if '*) return 0 ;; esac
    if [ "$lead" = yes ]; then
        case "$(printf '%s\n' "$words" | awk '{ print $2 }')" in because|since|cause|cuz|and) return 0 ;; esac
    fi
    awk -v lead="$lead" '
        BEGIN {
            both = " should shouldn'\''t shouldnt instead but rather however though although except unless actually wait "
            neg = " no not never nor dont doesnt didnt isnt wont cant wouldnt "
            yes = " yes yeah yep yup yea ya ok okay sure correct "
        }
        {
            for (i = (NR == 1 ? 2 : 1); i <= NF; i++) {
                w = " " $i " "
                if (index(both, w)) mixed = 1
                if (lead == "yes" && (index(neg, w) || $i ~ /n'\''t$/)) mixed = 1
                if (lead == "no" && index(yes, w)) mixed = 1
            }
        }
        END { exit !mixed }
    ' <<< "$words"
}

render() {
    printf 'READ-BACK-OWED rb=%s ask=%s reply="%s" — send the operator a one-line read-back, then: bash scripts/handover/chief-kit/reply-readback.sh confirm %s %s --words "<their confirming words>"\n' \
        "$2" "$3" "$4" "$(printf '%q' "$1")" "$2"
}

open_marks() {
    [ -e "$1.readback" ] || return 0
    [ -f "$1.readback" ] && [ -r "$1.readback" ] || return 1
    awk -F'\t' '
        $1 == "mark" { k++; id[k] = $2; row[k] = $2 "\t" $4 "\t" $5 }
        $1 == "confirm" { done[$2] = 1 }
        END { for (i = 1; i <= k; i++) if (!(id[i] in done)) print row[i] }
    ' "$1.readback"
}

scan() {
    [ "$#" -eq 3 ] || usage
    local inbox="$1" offset="$2" line="$3" tag text ask n state
    case "$line" in '- '*'[telegram '*']'*) ;; *) return 0 ;; esac
    tag="${line#*\[telegram }"; tag="${tag%%\]*}"
    tag="$(printf '%s' "$tag" | sed -E 's/ quote="([^"\\]|\\.)*"//')"
    text="${line#*\[telegram *\] }"
    classify "$text" || return 0
    text="$(printf '%s' "$text" | tr '\t' ' ')"
    ask="$(printf ' %s' "$tag" | sed -n 's/.* answers=\([0-9][0-9]*\).*/\1/p')"
    [ -n "$ask" ] || ask="$(printf ' %s' "$tag" | sed -n 's/.* ambiguous-answer=\([0-9,][0-9,]*\).*/ambiguous:\1/p')"
    [ -n "$ask" ] || ask="$(printf ' %s' "$tag" | sed -n 's/.* reply_to=\([0-9][0-9]*\).*/reply_to:\1/p')"
    [ -n "$ask" ] || ask=unbound
    state="new 1"
    if [ -e "$inbox.readback" ]; then
        state="$(awk -F'\t' -v o="$offset" '
            $1 == "mark" { k++; if ($3 == o) { print "old " $2; f = 1; exit } }
            END { if (!f) print "new " (k + 1) }
        ' "$inbox.readback")" || state=""
    fi
    case "$state" in
        "old "*) n="${state#old }" ;;
        "new "*)
            n="${state#new }"
            if ! printf 'mark\t%s\t%s\t%s\t%s\n' "$n" "$offset" "$ask" "$text" >> "$inbox.readback"; then
                echo "reply-readback: cannot record the mark in $inbox.readback" >&2
                n=unrecorded
            fi ;;
        *)
            echo "reply-readback: cannot read $inbox.readback" >&2
            n=unrecorded ;;
    esac
    render "$inbox" "$n" "$ask" "$text" || return 1
    [ "$n" != unrecorded ]
}

check_inboxes() {
    local inbox rows owed=0
    for inbox in "$@"; do
        if ! rows="$(open_marks "$inbox")"; then
            echo "reply-readback: refused — read-back owed: $inbox.readback cannot be read" >&2
            owed=1; continue
        fi
        [ -n "$rows" ] || continue
        owed=1
        printf '%s\n' "$rows" | while IFS='	' read -r n ask text; do
            printf 'reply-readback: refused — read-back owed on %s: rb=%s ask=%s reply="%s"\n' "$inbox" "$n" "$ask" "$text" >&2
        done
    done
    if [ "$owed" = 1 ]; then
        echo "reply-readback: send the operator a one-line read-back of each, then record the answer with: reply-readback.sh confirm <inbox> <n> --words \"<their confirming words>\"" >&2
        return 3
    fi
    return 0
}

gate() {
    local inbox="" here
    case "$#" in
        0) ;;
        2) [ "$1" = --inbox ] && [ -n "$2" ] || usage; inbox="$2" ;;
        *) usage ;;
    esac
    [ -n "$inbox" ] || inbox="${HIMMEL_CHIEF_INBOX:-}"
    if [ -z "$inbox" ] && [ -n "${CHIEF_NAME:-}" ]; then
        here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        . "$here/../../lib/merge-block-alert.sh" || { echo "reply-readback: refused — cannot load the chief inbox resolver" >&2; return 3; }
        inbox="$(_mba_chief_inbox_path "${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}" "$CHIEF_NAME")" \
            || { echo "reply-readback: refused — CHIEF_NAME '$CHIEF_NAME' names no inbox" >&2; return 3; }
    fi
    [ -n "$inbox" ] || return 0
    check_inboxes "$inbox"
}

cmd="${1:-}"; [ "$#" -gt 0 ] && shift
case "$cmd" in
    classify)
        [ "$#" -eq 1 ] || usage
        classify "$1" ;;
    scan)
        scan "$@" ;;
    open)
        [ "$#" -eq 1 ] || usage
        rows="$(open_marks "$1")" || { echo "reply-readback: cannot read $1.readback" >&2; exit 1; }
        [ -n "$rows" ] || exit 0
        printf '%s\n' "$rows" | while IFS='	' read -r n ask text; do
            printf 'READ-BACK-OWED rb=%s ask=%s reply="%s"\n' "$n" "$ask" "$text"
        done ;;
    check)
        [ "$#" -ge 1 ] || usage
        check_inboxes "$@"; exit $? ;;
    gate)
        gate "$@"; exit $? ;;
    confirm)
        [ "$#" -eq 4 ] && [ "$3" = --words ] && [ -n "$4" ] || usage
        case "$2" in ''|*[!0-9]*|0*) usage ;; esac
        if ! open_marks "$1" | awk -F'\t' -v n="$2" '$1 == n { f = 1 } END { exit !f }'; then
            echo "reply-readback: no open mark rb=$2 in $1.readback" >&2
            exit 1
        fi
        words="$(printf '%s' "$4" | tr '\t\n' '  ')"
        printf 'confirm\t%s\t%s\t%s\n' "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$words" >> "$1.readback" \
            || { echo "reply-readback: cannot record the confirmation in $1.readback" >&2; exit 1; }
        echo "CONFIRMED rb=$2" ;;
    *) usage ;;
esac
