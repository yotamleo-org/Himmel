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
#
# Exit: 0 ok (classify: mixed); 1 classify: not mixed, scan: the mark could not be recorded
# (its READ-BACK-OWED line still prints) or that line could not be printed, open: the mark file cannot be read, confirm: no
# open mark <n> or the confirmation cannot be written; 2 usage; 3 check: a mark is open or
# its file cannot be read.
#
# Mixed: the reply opens with a yes or no word and then carries a '?', or goes on
# with a word that argues the other way (after a yes: no, not, a n't word, should,
# instead, but, rather, "we said" and the like; after a no: a yes word, should,
# instead, but, rather, "we said" and the like). "Yes we should verify as part of
# completion of the work" (2026-11-28, meant as no) is mixed. A reply that does not
# open with yes or no ("1 yes 2 no", "recommended") is not. A false mark costs one
# read-back line and a miss costs a wrong signature, so the word lists are wide.
#
# inbox-follow.sh scans each telegram line it delivers, so the mark rides on the
# chief's WAKE telegram block. Marks live in <inbox>.readback, tab-separated rows:
#   mark <n> <inbox offset> <ask> <reply>
#   confirm <n> <UTC stamp> <words>
# <ask> is the line's answers= id, else ambiguous:<ids>, else reply_to:<message id>,
# else unbound. One follower per inbox writes marks, so <n> is the mark count + 1.
# check is the gate a helper that acts on an operator answer calls: rc 3 while any
# mark of the inboxes it is given is open (an unreadable mark file counts as open).
#
# Bash 3.2-compatible.
set -u
LC_ALL=C
export LC_ALL

usage() {
    sed -n '5,10p' "$0" | sed 's/^# //' >&2
    exit 2
}

classify() {
    local t words first w lead
    t="$(printf '%s' "$1" | sed "s/’/'/g" | tr '[:upper:]' '[:lower:]')"
    words="$(printf '%s' "$t" | tr -c "a-z0-9'" ' ')"
    # shellcheck disable=SC2086 # words holds only [a-z0-9'] and spaces: no glob
    set -- $words
    [ "$#" -gt 0 ] || return 1
    first="$1"; shift
    case "$first" in
        yes|yeah|yep|yup|yea|ya|ok|okay|sure|correct) lead=yes ;;
        no|nope|nah) lead=no ;;
        *) return 1 ;;
    esac
    case "$t" in *'?'*) return 0 ;; esac
    case " $words " in *' we said '*|*' only if '*) return 0 ;; esac
    for w in "$@"; do
        case "$w" in
            should|shouldn\'t|shouldnt|instead|but|rather|however|though|although|except|unless|actually|wait)
                return 0 ;;
        esac
        if [ "$lead" = yes ]; then
            case "$w" in
                no|not|never|nor|*n\'t|dont|doesnt|didnt|isnt|wont|cant|wouldnt) return 0 ;;
            esac
        else
            case "$w" in
                yes|yeah|yep|yup|yea|ya|ok|okay|sure|correct) return 0 ;;
            esac
        fi
    done
    return 1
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
        owed=0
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
            exit 3
        fi ;;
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
