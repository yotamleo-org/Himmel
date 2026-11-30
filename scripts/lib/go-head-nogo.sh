# shellcheck shell=bash

# go_head_nogo <verdicts-dir> <pr> <anchor> <head> <scope> - rc 0 when no judge NO-GO for <pr>
# holds <head>: go_nogo_after (a NO-GO at <head> or a descendant of it), skipping only a same-head
# NO-GO record that a qid's newest signed real GO at <head> names (go_supersede_of under <scope>,
# over the qid's records naming `pr: <pr>`). The set is the union of every qid's named records,
# with the OLDEST of those GOs' stamps as its line 1, so each skipped record is named by a real GO
# at the head and older than it. Only a record naming `pr: <pr>` can name one. rc 1 with the
# reason on stdout; rc 2 on a read failure.
go_head_nogo() {
    local LC_ALL=C qids q sset t oldest="" named="" rf cf frc tmpd hl
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    [ -n "$qids" ] || { go_nogo_after "$1" "$2" "$3" "$4"; return; }
    tmpd=$(mktemp -d "${TMPDIR:-/tmp}/go-head-nogo.XXXXXX") || { printf 'cannot make a scratch directory to read the verdicts of PR %s\n' "$2"; return 2; }  # prim-ok: a sourced lib for go.sh and merge-on-green.sh, neither of which loads prim.sh
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        if ! mkdir "$tmpd/$q"; then rm -rf "$tmpd"; printf 'cannot stage the verdicts of %s\n' "$q"; return 2; fi
        for rf in "$1/$q"/*.md; do
            [ -e "$rf" ] || continue
            cf="$tmpd/$q/${rf##*/}"
            if ! cp "$rf" "$cf"; then rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2; fi
            frc=0; hl=$(go_header_lines "$cf") && { grep -qxE -e "pr: ${2}" <<< "$hl" || frc=$?; } || frc=2
            case "$frc" in
                0) ;;
                1) rm -f "$cf" || { rm -rf "$tmpd"; printf 'cannot set aside the verdict %s of another PR\n' "$rf"; return 2; } ;;
                *) rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2 ;;
            esac
        done
        sset=$(go_supersede_of "$tmpd/$q" "$4" "$5") || { rm -rf "$tmpd"; printf '%s\n' "$sset"; return 2; }
        [ -n "$sset" ] || continue
        t=${sset%%$'\n'*}
        if [ -z "$oldest" ] || [[ $t < $oldest ]]; then oldest=$t; fi
        named="$named${sset#*$'\n'}"$'\n'
    done <<< "$qids"
    rm -rf "$tmpd"
    if [ -z "$oldest" ]; then
        go_nogo_after "$1" "$2" "$3" "$4"
        return
    fi
    sset="$oldest"$'\n'"$named"
    go_nogo_after "$1" "$2" "$3" "$4" "$sset" "$5"
}
