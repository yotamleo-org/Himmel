#!/usr/bin/env bash
# PreToolUse file-write guard. A write into a specs/decisions directory is
# refused when it would give a decision file a number another file already holds, a number nothing reserved, or when it
# touches a verbatim-disposition file (only `rulings-in-force.sh dispose new` and ask-question.ts write those).
# Reads only the target path, the directory listing and the ledger next to it; never command text.
# A security fence, so it fails closed: a missing jq or an unreadable ledger denies a write that names a decision file.
# It has no bypass variable; the deny text names the replacement (rulings-in-force.sh next-id, or dispose new).
set -uo pipefail

here=${BASH_SOURCE[0]%/*}
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
repo=$(cd -P "$here/../.." 2>/dev/null && pwd -P) || repo="<primary checkout>"  # swallow-ok: an unresolved checkout is a placeholder in the deny text; the deny still happens

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-decision-number.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
deny() {
    local msg="guard-decision-number: $1" reason
    if command -v jq >/dev/null 2>&1 && reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null); then  # swallow-ok: a failed encode falls to the fixed deny text below; the deny still happens
        :
    else
        reason='"guard-decision-number: this write to specs/decisions is refused. Take a number with rulings-in-force.sh next-id; write dispositions with dispose new"'
    fi
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

if command -v cat >/dev/null 2>&1; then
    input=$(cat) || deny "the hook payload could not be read"
else
    input=""
    IFS= read -r -d '' input || true  # swallow-ok: read returns 1 at end of input with no NUL; input holds every byte read
fi

raw_names_decision() { case "$input" in *verbatim-d*) return 0 ;; esac; return 1; }

command -v jq >/dev/null 2>&1 || { raw_names_decision && deny "jq is not on PATH, so a write naming a decision file cannot be checked"; exit 0; }

path=$(printf '%s' "$input" | jq -j '(.tool_input.file_path // "") | if type == "string" then . else "" end' 2>/dev/null) || path=""  # swallow-ok: an unparsable payload names no path; the raw-name check below denies one that mentions a decision file
cwd=$(printf '%s' "$input" | jq -j '(.cwd // "") | if type == "string" then . else "" end' 2>/dev/null) || cwd=""  # swallow-ok: no cwd falls back to this process's directory
if [ -z "$path" ]; then
    raw_names_decision && ! printf '%s' "$input" | jq -e . >/dev/null 2>&1 && deny "the payload names a decision file but cannot be parsed"
    exit 0
fi

case "$path" in
    /*) abs=$path ;;
    *) case "$cwd" in /*) abs="$cwd/$path" ;; *) abs="$PWD/$path" ;; esac ;;
esac

lexical() {
    local out="" comp oldifs=$IFS
    set -f
    IFS=/
    # shellcheck disable=SC2086  # splitting on / is the point
    set -- $1
    IFS=$oldifs
    set +f
    for comp in "$@"; do
        case "$comp" in
            ''|.) ;;
            ..) out=${out%/*} ;;
            *) out="$out/$comp" ;;
        esac
    done
    printf '%s' "$out"
}

physical() {
    local cur=/ tail="" comp oldifs=$IFS next
    set -f
    IFS=/
    # shellcheck disable=SC2086  # splitting on / is the point
    set -- $1
    IFS=$oldifs
    set +f
    for comp in "$@"; do
        case "$comp" in
            ''|.) ;;
            ..)
                if [ -n "$tail" ]; then tail=${tail%/*}; else cur=$(cd -P "$cur/.." 2>/dev/null && pwd -P) || cur=/; fi  # swallow-ok: an unreadable parent falls back to the root, which matches no specs/decisions directory
                ;;
            *)
                if [ -z "$tail" ] && [ -d "$cur/$comp" ] && next=$(cd -P "$cur/$comp" 2>/dev/null && pwd -P); then  # swallow-ok: a directory that cannot be entered is kept as written, and the lexical form is matched as well
                    cur=$next
                else
                    tail="$tail/$comp"
                fi
                ;;
        esac
    done
    if [ "$cur" = / ]; then printf '%s' "${tail:-/}"; else printf '%s%s' "$cur" "$tail"; fi
}

lex=$(lexical "$abs")
phys=$(physical "$abs")
base=${phys##*/}
dir=${phys%/*}
lexdir=${lex%/*}

case "$dir" in */specs/decisions) ;; *) case "$lexdir" in */specs/decisions) ;; *) exit 0 ;; esac ;; esac

next_id_cmd="bash $repo/scripts/handover/chief-kit/rulings-in-force.sh next-id --bucket ${dir%/specs/decisions}"

case "$base" in
    verbatim-disposition-*.txt)
        deny "$phys is a verbatim-disposition file; those are written only by dispose new (and by ask-question.ts answer), never by hand. Use
    bash $repo/scripts/handover/chief-kit/rulings-in-force.sh dispose new --bucket ${dir%/specs/decisions} --key <KEY> --label <label> --words-file <file>"
        ;;
    verbatim-decision-*.txt) ;;
    *) exit 0 ;;
esac

if [ -e "$dir/$base" ] || [ -L "$dir/$base" ]; then exit 0; fi

rest=${base#verbatim-decision-}
if ! [[ $rest =~ ^([1-9][0-9]*)-.+ ]]; then
    deny "$base does not start verbatim-decision-<n>- with <n> a decimal number with no leading zero. Take the number with
    $next_id_cmd
then name the file verbatim-decision-<n>-<what>.txt."
fi
n=${BASH_REMATCH[1]}

for f in "$dir"/verbatim-decision-"$n"-*; do
    if [ -e "$f" ] || [ -L "$f" ]; then
        deny "decision $n already has a file: ${f##*/} (in $dir). Two files with one number leave a citation of $n pointing at two rulings. Take a fresh number with
    $next_id_cmd"
    fi
done

ledger="$dir/rulings-in-force.jsonl"
held=""
if [ -r "$ledger" ]; then
    held=$(jq -r --arg n "$n" 'select((.id | type) == "number" and (.id | tostring) == $n) | 1' "$ledger" 2>/dev/null | head -n 1) || held=""  # swallow-ok: an unreadable ledger holds no row for n, so the write is denied below
fi
[ -n "$held" ] || deny "decision number $n is not reserved: the ledger $ledger has no row for it, and no next-id placeholder. A number picked by hand can clash with another session's. Take one with
    $next_id_cmd
then write the file under the number it prints."
exit 0
