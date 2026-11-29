# shellcheck shell=bash

# go_head_nogo <verdicts-dir> <pr> <anchor> <head> <scope> - rc 0 when no judge NO-GO for <pr>
# holds <head>: go_nogo_after (a NO-GO at <head> or a descendant of it), with the cutoff the
# newest signed real GO at <head> of any qid of go_pr_qids (go_real_go_time under <scope>), so a
# same-head NO-GO written before that GO no longer holds it. Only a record naming `pr: <pr>` can
# supply the cutoff. rc 1 with the reason on stdout; rc 2 on a read failure.
go_head_nogo() {
    local LC_ALL=C qids q t cut="" rf cf frc tmpd cr=$'\r'
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    [ -n "$qids" ] || { go_nogo_after "$1" "$2" "$3" "$4" ""; return; }
    tmpd=$(mktemp -d "${TMPDIR:-/tmp}/go-head-nogo.XXXXXX") || { printf 'cannot make a scratch directory to read the verdicts of PR %s\n' "$2"; return 2; }  # prim-ok: a sourced lib for go.sh and merge-on-green.sh, neither of which loads prim.sh
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        if ! mkdir "$tmpd/$q"; then rm -rf "$tmpd"; printf 'cannot stage the verdicts of %s\n' "$q"; return 2; fi
        for rf in "$1/$q"/*.md; do
            [ -e "$rf" ] || continue
            cf="$tmpd/$q/${rf##*/}"
            if ! cp "$rf" "$cf"; then rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2; fi
            frc=0; grep -qxE -e "pr: ${2}${cr}?" "$cf" || frc=$?
            case "$frc" in
                0) ;;
                1) rm -f "$cf" || { rm -rf "$tmpd"; printf 'cannot set aside the verdict %s of another PR\n' "$rf"; return 2; } ;;
                *) rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2 ;;
            esac
        done
        t=$(go_real_go_time "$tmpd/$q" "$4" "$5") || { rm -rf "$tmpd"; printf '%s\n' "$t"; return 2; }
        if [ -n "$t" ] && { [ -z "$cut" ] || [[ $t > $cut ]]; }; then cut=$t; fi
    done <<< "$qids"
    rm -rf "$tmpd"
    go_nogo_after "$1" "$2" "$3" "$4" "$cut"
}
